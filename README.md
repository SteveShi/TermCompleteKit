# TermCompleteKit

[简体中文](README.zh-CN.md)

Native macOS terminal command autocomplete engine and cursor-following Liquid Glass popup UI (Swift 6.0, macOS 15+, zero third-party runtime dependencies).

## Architecture

- **`TermCompleteKitCore`**: Command line parser (quotes, pipes, env prefixes, mid-line editing, OSC 7502 shell state, remote prompt extraction), compiled MIT Fig autocomplete SQLite database (700+ CLI tools, 45k+ subcommands, 115k+ options) with SHA-256 verified atomic online updates, fuzzy ranking, native dynamic generators (local FS, remote SFTP protocol bridge, Git, Docker, `package.json`, `Makefile`, `~/.ssh/config`, shell history), and zero-fork zsh/bash/fish shell integration scripts.
- **`TermCompleteKitUI`**: Non-activating cursor-following Liquid Glass `NSPanel`, keyboard navigation controller (`↑`/`↓`/`Tab`/`Enter`/`Esc`), and automatic silence guards for alternate-screen TUIs (`vim`/`htop`), password prompts (secure input), and CJK IME composition.

## Building & Updating the Spec Database

```bash
node scripts/build_completion_db.mjs \
  --src /path/to/withfig-autocomplete/src \
  --out /tmp/completions.sqlite \
  --release-dir ./release-assets
```

## License

MIT License. Bundled completion specifications are compiled from MIT-licensed open-source autocomplete definitions (`withfig/autocomplete`).
