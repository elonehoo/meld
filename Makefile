.PHONY: help release

help:
	@echo "make release    用 bumpr 选择版本，确认后发布 Meld"

release:
	@./script/bump_version.sh --release
