# research

给 coding agent 用的「多来源核查研究」skill：对一个需要多来源、可核查的问题走完 拆角度 → 搜索 → 抓取 → 核验 → 报告。每条主张通不通过由脚本计票，而不是靠驱动者自觉。

- 账本在目标项目的 `docs/.local/research/`，只由 `scripts/research_ctl.sh` 写；手改账本会被封条判为篡改（退出 12）。
- 门禁全在 bash + perl 里，退出码就是结论：`3` 未完成、`12` 不可信、`1` 拒绝。
- 报告只用核验通过的主张。轻档（`init … light`）以 `export-refs` 收尾，不要求写报告，适合给别的工作当前置依据。
- 账本词汇、命令输出和报告是中文。

## 安装

放进宿主的 skill 目录，例如：

```bash
git clone https://github.com/counterfactual5/research.git ~/.agents/skills/research
```

目录名必须是 `research`：宿主按 skill 名找它，别的 skill 也按这个名字引用它。仓库名与目录名不同时才需要显式指定目标目录，上面这条已经指定了。

也可以软链：`ln -s <克隆路径> ~/.agents/skills/research`。脚本自带 `say_next` / `say_human_stop` 与内联引号，不依赖别的 skill 的脚本。

## 依赖

- macOS 或 Linux，bash 3.2+、perl（只用核心模块 JSON::PP、Digest::SHA）、git、curl
- 宿主要能派发只读子代理（scout、核验者），派发方式按宿主环境定
- 至少有一条取来源的途径：联网检索，或本地仓库 / 文件 / MCP 来源。纯本地调研不要求联网

## 用法

唯一入口是 `scripts/research_ctl.sh`，启动与各阶段的做法见 [SKILL.md](SKILL.md) 与 `references/`：

```bash
bash scripts/research_ctl.sh init <项目目录> "<问题原话>"         # 标准档
bash scripts/research_ctl.sh init <项目目录> "<问题原话>" light   # 轻档
```

## 测试

```bash
bash tests/run.sh '=research-ledger'
```

测试不联网、不碰钥匙串、不改检出目录；research 从本仓库暂存，不需要别的 skill。

## 许可证

MIT，全文见 [LICENSE](LICENSE)。
