# TermCompleteKit

[English](README.md)

面向 macOS 终端的原生命令提示引擎与光标跟随 Liquid Glass 补全浮窗库（Swift 6.0，macOS 15+，零第三方运行时依赖）。

## 模块结构

- **`TermCompleteKitCore`**：命令行解析器（引号、管道、环境变量前缀、行中编辑、OSC 7502 编辑态同步、远程 SSH 提示符剥离）、离线编译的完整开源 MIT Fig Spec SQLite 数据库（700+ CLI、4.5 万+ 子命令、11.5 万+ 选项）与 SHA-256 校验原子在线更新器、模糊排序、原生动态生成器（本地文件、远端 SFTP 协议桥接、Git、Docker、`package.json`、`Makefile`、`~/.ssh/config`、Shell 历史）以及零 fork 的 zsh/bash/fish 集成脚本。
- **`TermCompleteKitUI`**：不抢焦点的光标跟随 Liquid Glass 浮窗（`NSPanel`）、键盘导航控制器（`↑`/`↓`/`Tab`/`Enter`/`Esc`），自动避让全屏 TUI（`vim`/`htop`）、密码输入（Secure Input）及中文 IME 拼字。

## 编译与更新离线命令库

```bash
node scripts/build_completion_db.mjs \
  --src /path/to/withfig-autocomplete/src \
  --out /tmp/completions.sqlite \
  --release-dir ./release-assets
```

## 许可证

MIT License。内置命令补全数据库编译自 MIT 协议开源命令规范（`withfig/autocomplete`）。
