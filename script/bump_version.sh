#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

command -v bumpr >/dev/null || { echo "请安装 bumpr https://github.com/elonehoo/bumpr" >&2; exit 1; }
change="${1:-}"
mode="${2:-}"
stable='^[0-9]+\.[0-9]+\.[0-9]+$'
if [[ $# == 1 && "$change" == --release ]]; then
  mode=--release
  if [[ ! -t 0 || ! -t 2 ]]; then
    echo "请在交互式终端中运行 make release。" >&2
    exit 1
  fi
  if [[ "$(git branch --show-current)" != main ]]; then
    echo "请在 main 分支发布 Meld。" >&2
    exit 1
  fi
  head="$(git rev-parse HEAD)"
  while true; do
    # bumpr sends its picker to stderr and the selected version to stdout.
    plan="$(bumpr --dry-run --json)"
    if [[ -z "$plan" ]]; then echo "已取消发布。"; exit 0; fi
    change="$(printf '%s' "$plan" | plutil -extract to raw -)"
    if [[ "$change" =~ $stable ]]; then break; fi
    echo "Meld 只发布 X.Y.Z 正式版，请选择 patch、minor、major 或自定义正式版本号。" >&2
  done
elif [[ $# -gt 2 || ( ! "$change" =~ ^(patch|minor|major)$ && ! "$change" =~ $stable ) ||
        ( -n "$mode" && "$mode" != --dry-run && "$mode" != --tag ) ]]; then
  echo "Usage: $0 --release | patch|minor|major|X.Y.Z [--dry-run|--tag]" >&2
  exit 2
fi

plist=Resources/Info.plist
if [[ "$mode" == --tag || "$mode" == --release ]]; then
  git ls-files --error-unmatch "$plist" >/dev/null
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "还有未提交的改动。请先提交或用 git stash 收起改动后再发布。" >&2
    exit 1
  fi
fi

# bumpr edits one version group per invocation. Publish both changes together.
mkdir -p .build
stage="$(mktemp -d .build/meld-version.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Resources"
cp bumpr.toml "$stage/"
cp "$plist" "$stage/$plist"
old="$(plutil -extract CFBundleShortVersionString raw "$stage/$plist")"
build="$(plutil -extract CFBundleVersion raw "$stage/$plist")"
if [[ ! "$build" =~ ^[0-9]+$ ]]; then echo "Expected an integer CFBundleVersion" >&2; exit 1; fi
bumpr -C "$stage" "$change" --yes >/dev/null
version="$(plutil -extract CFBundleShortVersionString raw "$stage/$plist")"
if ! awk -v a="$old" -v b="$version" 'BEGIN {
  split(a, x, /[.]/); split(b, y, /[.]/)
  for (i=1; i<=3; i++) if (x[i] != y[i]) exit (x[i]+0 > y[i]+0)
  exit 1
}'; then
  echo "The release version must increase" >&2
  exit 1
fi
next=$((10#$build + 1))
bumpr -C "$stage" "$next" --yes --from "$build" --file "$plist" \
  --pattern '<key>CFBundleVersion</key>\s*<string>([0-9]+)</string>' >/dev/null
test "$(plutil -extract CFBundleVersion raw "$stage/$plist")" = "$next"
echo "Meld $old ($build) -> $version ($next)"
if [[ "$mode" == --dry-run ]]; then exit 0; fi

tag="v$version"
if [[ -n "$mode" ]] && git show-ref --verify --quiet "refs/tags/$tag"; then
  echo "Tag $tag already exists" >&2
  exit 1
fi
if [[ "$mode" == --release ]]; then
  if ! read -r -p "提交版本变更并推送 main 和 $tag 到 origin，触发 GitHub Release？[y/N] " answer ||
     [[ ! "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
    echo "已取消发布。"
    exit 0
  fi

  refs="$(git ls-remote --refs origin refs/heads/main "refs/tags/$tag")"
  if grep -Fq "refs/tags/$tag" <<< "$refs"; then
    echo "远程标签 $tag 已存在，未更改本地版本。" >&2
    exit 1
  fi
  remote="$(awk '$2 == "refs/heads/main" { print $1 }' <<< "$refs")"
  if [[ -n "$remote" ]] && ! git merge-base --is-ancestor "$remote" "$head"; then
    echo "本地缺少 origin/main 上的提交，请先同步。" >&2
    exit 1
  fi
  if [[ "$(git branch --show-current)" != main || "$(git rev-parse HEAD)" != "$head" ||
        -n "$(git status --porcelain)" ]]; then
    echo "确认期间工作区有变动，请重新运行 make release。" >&2
    exit 1
  fi
fi
mv "$stage/$plist" "$plist"
if [[ "$mode" == --tag || "$mode" == --release ]]; then
  git commit --only -m "chore: release $tag" -- "$plist"
  git tag -a "$tag" -m "chore: release $tag"
fi
if [[ "$mode" == --release ]]; then
  if ! git push --atomic --no-follow-tags origin refs/heads/main "refs/tags/$tag"; then
    echo "已保留本地提交和 ${tag}。检查远程状态后可重试，无需再次升版。" >&2
    echo "git push --atomic --no-follow-tags origin refs/heads/main refs/tags/$tag" >&2
    exit 1
  fi
  echo "已推送 ${tag}，发布进度见 https://github.com/elonehoo/meld/actions/workflows/release.yml"
fi
