# research

给 coding agent 用的「多来源核查研究」skill：对一个需要多来源、可核查的问题走完 拆角度 → 搜索 → 抓取 → 核验 → 报告。每条主张通不通过由脚本计票，而不是靠驱动者自觉。

- 账本在目标项目的 `docs/.local/research/`，账本本身只由 `scripts/research_ctl.sh` 写；手改封条罩住的八个账本文件会被判为篡改（退出 12）。
- 门禁全在 bash + perl 里，退出码就是结论：`3` 未完成、`12` 不可信、`1` 拒绝。
- 报告只用核验通过的主张。轻档（`init … light`）以 `export-refs` 收尾，不要求写报告，适合给别的工作当前置依据。
- 账本词汇、命令输出和报告是中文。

## 安装

放进宿主的 skill 目录，例如：

```bash
git clone https://github.com/counterfactual5/research.git ~/.agents/skills/research
```

本仓库不发版、不打标签，`main` 是唯一的分支。要复现某一天的行为，先记下当时的 commit sha（`git rev-parse HEAD`），再检出它：

```bash
git -C ~/.agents/skills/research checkout <commit sha>
```

目录名必须是 `research`：宿主按 skill 名找它，别的 skill 也按这个名字引用它。仓库名与目录名不同时才需要显式指定目标目录，上面这条已经指定了。

也可以软链：`ln -s <克隆路径> ~/.agents/skills/research`。脚本自带 `say_next` / `say_human_stop` 与内联引号，不依赖别的 skill 的脚本。

skill 在目标项目里写 `docs/.local/`：问题原文、主张与引句、抓回来的页面缓存、`evidence_providers.tsv`。目标项目的 `.gitignore` 里要有 `docs/.local/`；本仓库自己的 `.gitignore` 已经写了。

## 依赖

- macOS 或 Linux，bash 3.2+、perl（只用核心模块 Digest::SHA、Digest::MD5、File::Temp、File::Basename、Cwd、Encode、File::Path）、git、curl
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
bash tests/run.sh                      # 全部组
bash tests/run.sh '=research-ledger'  # 只跑一组
```

组名：`research-ledger`（账本、计票、封条、报告检查）、`research-ledger-gates`（引句核对、投票独立性、路径归一）、`research-matrix-gates`（矩阵门禁）。

测试不联网、不碰钥匙串、不改检出目录；research 从本仓库暂存，不需要别的 skill。

## 许可证

MIT，全文见 [LICENSE](LICENSE)。
