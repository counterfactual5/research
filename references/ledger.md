本文件只讲 research 的账本：有哪些文件、每个字段是什么、脚本在什么情况下拒绝；怎么读写账本见 [SKILL.md](../SKILL.md)。

目录：[位置与文件](#位置与文件) · [字段](#字段) · [本地来源](#本地来源) · [拒绝与放行](#拒绝与放行) · [封条与篡改](#封条与篡改) · [枚举矩阵](#枚举矩阵) · [给别的 skill 用](#给别的-skill-用)

## 位置与文件

账本在 `<目录>/docs/.local/research/`，一个研究运行一套：

| 文件 | 一行是什么 | 谁写 |
|---|---|---|
| `question.txt` | 问题原话 | `init` |
| `angles.tsv` | 一个搜索角度 | `angle add` |
| `sources.tsv` | 一个来源 | `source add` |
| `fetch.tsv` | 一次抓取结果 | `source fetch` |
| `claims.tsv` | 一条主张 | `claim add` |
| `votes.tsv` | 一票 | `verify vote` |
| `profile.tsv` | 运行档（空 = standard；`light` 一行） | `init` |
| `cache/` | `claim add` 时取回的来源页面和状态码；mcp 来源的快照 | `claim add` / `source snapshot` |
| `.key` | 封条 | 每次写入后自动更新 |
| `plan.md` | 取舍与假设 | 驱动者手写，不在封条范围内 |

除 `question.txt`、`.key`、`plan.md` 之外都是制表符分隔的 TSV，没有表头。不要用编辑器打开再保存：有些编辑器会把制表符换成空格或改掉行尾，封条就会失效。

## 字段

**`angles.tsv`**：`编号` `标签` `搜索词` `理由`

**`sources.tsv`**：`编号` `URL` `去重键` `标题` `角度` `相关度` `状态`

- 编号形如 `s01`，只增不减。被预算挤掉的来源保留原行，编号不会分给别的来源
- 第二列放**定位符**：网页是完整的 http(s) 地址，本地来源是 `repo:` / `file:` / `mcp:` 定位符（见 [本地来源](#本地来源)）。列没有加，类型由前缀推断
- 去重键由脚本算，驱动者不填
- 状态：`active`（要抓）或 `dropped`（被更相关的结果挤掉，不抓）

**`fetch.tsv`**：`来源编号` `质量` `发布日期`

**`claims.tsv`**：`编号` `来源编号` `重要性` `主张` `引句` `引句核对` `页面校验和`

- 引句核对：`ok`（`claim add` 时脚本对着原页面验过，校验和是那一版页面的）或 `unchecked`（页面取不到或文字太少，没验成）。本地来源对着的是那个 commit 里的文件、磁盘上那个文件，或 mcp 的快照。旧账本只有前五列，读作 `unchecked`。引文里用省略号隔开的每一段都对着页面查，短的段也查
- 页面缓存在 `cache/<来源编号>.page`，状态码在 `cache/<来源编号>.status`；缓存不在封条范围内，行里的校验和才是凭据

**`votes.tsv`**：`主张编号` `票号` `结论` `把握` `证据` `反方来源` `投票人`

- 投票人（第七列，新票必写）：`self`（`RESEARCH_VOTER=self`，驱动者自投）、`dispatch:dN`（`RESEARCH_VOTER=dN` 或 `dispatch:dN`，绑定子代理派发回执）、`unattested`（未设 `RESEARCH_VOTER`）。旧账本缺第七列或为空时读作 `unattested`——**不再**把空列当成独立核验。`stats` 有 `self_votes` / `attested_votes` / `unattested_votes`

值的取值范围：

| 字段 | 可选值 |
|---|---|
| 相关度 | `high` `medium` `low` |
| 质量 | `primary` `secondary` `blog` `forum` `unreliable` `failed` |
| 重要性 | `central` `clause` `supporting` `tangential` |
| 结论 | `refuted` `upheld` `unverifiable`（只有清单上的 `central` 主张有结论；`supporting` / `tangential` 主张和排在清单之外的 `central` 主张为 `unvetted`，不派票） |
| 把握 | `high` `medium` `low` |

值里的制表符和换行会被换成空格，所以一条值再长也只占一行。

## 本地来源

来源不只有网页：仓库里钉住某个 commit 的一个文件、磁盘上的一个文件、一次 MCP 工具调用的结果都能入账。**定位符放在原 URL 那一列，不加列**，类型由前缀推断：

| 前缀 | 写法 | 脚本怎么读它 |
|---|---|---|
| `repo:` | `repo:<仓库绝对路径>@<commit>:<仓库内路径>` | `git -C <仓库> show <commit>:<路径>`：不 checkout，不动工作区。路径里的 `.` 与 `..` 会被归一，账本里存的是归一后的路径，所以同一个文件写成两种样子也只算一个来源；路径爬到仓库根之上会被拒绝 |
| `file:` | `file:<文件绝对路径>` | 直接读那个文件 |
| `mcp:` | `mcp:<server>/<tool>@<args-hash>` | 没有自己的页面：`source snapshot` 存下的快照就是它的页面 |

- repo 来源**必须钉 commit**（缺了报 `REFUSED: a repo source must pin a commit`），仓库路径和 file 路径都必须是绝对路径
- 定位符末尾可以带 `#L<起>-L<止>`，告诉读者引句在哪几行：它只是提示，**不进去重键**，同一个文件换一个行范围仍是同一个来源
- 去重键：repo = 仓库 realpath + commit + 规范化后的仓库内相对路径；file = 文件 realpath；mcp = `<server>/<tool>/<args-hash>`；http 的键逐字不变。重复照旧报 `NOTE: dupe sNN`

mcp 来源要先存快照才能加主张：

```bash
bash <本目录>/scripts/research_ctl.sh source snapshot <目录> <来源编号> <文件>
```

只许 mcp 来源用（别的来源报 `REFUSED: only an mcp source takes a snapshot`），文件缺失或为空会被拒。成功时把文件**原样复制**成 `cache/<来源编号>.page`、状态码写 `200`，引句就对着这份快照校验；没有快照的 mcp 来源 `claim add` 直接拒绝（`RESEARCH_NO_FETCH=1` 也要有快照）。

取页：本地定位符由 `scripts/local_fetch.sh` 只读取回，不联网。状态只有四种：`200` 读到了、`404` 没有这个文件 / commit / 快照、`403` 是密钥文件（什么都不写）、`000` 定位符写错或读不出。

质量封顶：数据表 [local-quality.tsv](local-quality.tsv)（改表即可增删，不用改脚本）在 `source fetch` 时按路径压档，语义与 host-ceiling 相同——**封顶不抬档**：表里的 `primary` 行在现有档位下等价于不压档，只有 `secondary` 行和 `deny` 行改变结果；只对 repo / file 生效，mcp 不压档。`deny` 行（密钥、凭据）命中就在 `source add` 拒绝，账本和缓存里都不会有它。

本地来源的页面文字下限是 1 个字符（http 要 300），所以一个 20 字符的桩文件也能通过引句校验。正因为如此，本地 `clause` 的引句另有 40 字符下限（按字符计，不按字节），见下表。

## 拒绝与放行

写入被拒绝时退出 1，并打印 `REFUSED:` 加原因。**拒绝不是失败**，账本没有被改动，照提示做下一步即可。账本不可信或不存在不在此列：那是退出 12，见下文「封条与篡改」。

| 情况 | 输出 | 退出码 | 下一步 |
|---|---|---|---|
| 来源与已有的重复 | `NOTE: dupe sNN` | 0 | 不用处理 |
| 名额已满，新结果不更相关 | `NOTE: budget -` | 0 | 不用处理 |
| 名额已满，新结果更相关 | `NOTE: budget sNN` | 0 | `sNN` 不抓，抓新这条 |
| 同一目录已有运行 | `REFUSED: a research run already exists` | 1 | 照 `NEXT:` 跑 `resume` |
| 超过 6 个角度 | `REFUSED: at most 6 angles` | 1 | 直接进搜索 |
| 来源没抓取就加主张 | `REFUSED: source sNN was not fetched` | 1 | 先 `source fetch` |
| 来源质量为 `failed` / `unreliable` | `REFUSED: a source of quality … yields no claims` | 1 | 这条来源不出主张 |
| 抓取已被挤掉的来源 | `REFUSED: source sNN was dropped` | 1 | 不抓它 |
| 票号已用过 | `REFUSED: vote N on cNN is already recorded` | 1 | 用另一个票号 |
| 同一投票人给同一条主张投第二票 | `REFUSED: the voter dispatch:dN already voted on cNN …` | 1 | 派另一个投票人；票号也别重复 |
| 给排在清单之外的主张投票 | `REFUSED: claim cNN is beyond the claim budget` | 1 | 不投；它是 `unvetted`，报告局限里写明 |
| 主张回显对不上 / 太短 | `REFUSED: the echo does not match claim cNN` | 1 | 这票属于别的主张，改记到它的主张名下 |
| 来源定位符既不是完整的 http(s) 地址，也不是合法的本地定位符 | `REFUSED: the URL must be a full http(s) address` | 1 | 搜索结果没有 URL 就不入账；本地来源照 [本地来源](#本地来源) 的三种写法 |
| repo 来源没钉 commit | `REFUSED: a repo source must pin a commit` | 1 | 补上 `@<commit>`，用 `git rev-parse HEAD` 取 |
| repo 来源的路径爬到仓库根之上 | `REFUSED: a repo source must name a path inside the repository …` | 1 | 换仓库内的路径；`..` 会被归一，但不能往上爬 |
| 路径像密钥文件 | `REFUSED: <路径> looks like a secret file; it is never fetched or cached` | 1 | 换来源；账本和缓存里都不会有它 |
| mcp 来源没有快照就加主张 | `REFUSED: an mcp source needs source snapshot first` | 1 | 先 `source snapshot <目录> <编号> <文件>` |
| 快照文件缺失或为空 / 来源不是 mcp | `REFUSED: the snapshot file … is missing or empty` / `REFUSED: only an mcp source takes a snapshot` | 1 | 换一个非空文件；只有 mcp 来源存快照 |
| `clause` 的来源不是 `primary` | `REFUSED: a clause claim comes from a primary source only` | 1 | 用 `supporting`，或改成 `central` 让它被投票 |
| `clause` 的引句没验成（`unchecked`） | `REFUSED: a clause claim needs its quote checked against the page` | 1 | 引页面原文，或用 `supporting` |
| `clause` 主张不是引句的原文片段 | `REFUSED: a clause claim must be a verbatim part of its quote …` | 1 | 照抄引句里的一段原文（标点可略，词要一样），或标 `central`，让它被投票 |
| 本地来源的 `clause` 引句短于 40 个字符 | `REFUSED: a clause claim from a local source needs a quote of at least 40 characters` | 1 | 引整句（按字符计，中文一个字算一个），或标 `central` |
| 引文不在来源页面上 | `REFUSED: the quote is not on the page of source sNN` | 1 | 重新抓页面，照原文引，不要转述 |
| 引文只有省略号、没有文字可查 | `REFUSED: the quote has no text to check against the page …` | 1 | 引原文，别拿省略号当引文 |
| 来源页面答 404 / 410 | `REFUSED: … the page is gone` | 1 | `source fetch <目录> <编号> failed`，这个来源不出主张 |
| 证据为空 | 退出 2（用法错误） | 2 | 补上具体理由 |
| 参数个数或取值不对 | 用法说明 | 2 | 对照用法改 |

去重的规则：主机名、路径、查询串都不分大小写，去掉 `www.`、端口号、末尾斜杠，去掉 `utm_*`、`gclid`、`fbclid`、`msclkid` 这些追踪参数，忽略 `#` 之后的部分。这比多数服务器实际需要的更严格，是有意的：同一个页面以两种写法被抓两遍，会变成两个来源、两套主张。本地来源按它指向的东西去重（仓库 realpath + commit + 规范化相对路径、文件 realpath、mcp 的 server/tool/args-hash），行号提示 `#L…` 不参与。

`status` 的 `quant_central` 数主张文本含「数字+单位」的 `central` 主张（与 `report check` 同一套数字识别）；它为 0、账本里**至少有一条 `central`**、且已有 `confirmed` 时 `pool_note` 给一句 NOTE，提示补搜检查点（只数结构，不判断意图）。纯 `clause` 确认、没有 `central` 的跑（文本横评常见）不打这条 NOTE。`quant_confirmed` 数其中已确认的：有定量主张、但没有一条活过核验（例如官方营销倍数被反驳）时同样给 NOTE，`verify done` 也会打印——这时报告里的数字都是未核验旁证。

页面校验用 `curl --compressed` 取页面（自动解压 gzip；若缓存仍以 `1f 8b` 开头，脚本再 `gzip -dc` 一次）。本地定位符（`repo:` / `file:` / `mcp:`）不走 curl，由 `scripts/local_fetch.sh` 只读取回。`RESEARCH_NO_FETCH=1` 跳过校验（所有引句记为 `unchecked`，无网络环境用）；`RESEARCH_FETCH_CMD=<命令>` 换掉 curl（以 `<命令> <url> <输出文件>` 调用，标准输出打印 HTTP 状态码，测试用）。这两个开关对本地定位符同样生效：设了 `RESEARCH_FETCH_CMD` 就由它取页，本地路径不再走 `local_fetch.sh`；`RESEARCH_NO_FETCH=1` 时本地引句也记 `unchecked`（因而 `clause` 会被拒），但 mcp 来源仍然必须有快照。页面答 403 或 406（有的站拒绝浏览器式 UA 或没有 `Accept`）时，只读地换一套头（`curl/8.4.0` UA + `Accept: text/html`）重试一次，超时不变、不重试第三次；请求没完成（状态码 `000`：连接被重置、TLS 或 HTTP/2 帧错误、超时；或响应头已到、正文没传完——curl 非零退出，哪怕它打印的是 `200`）时用同一套头重试一次，两次都没完成才把引句记为 `unchecked`，没传完的状态码也不进缓存；换 `RESEARCH_FETCH_CMD` 时换头重试以第三个参数 `alt` 调用。

预算：最多抓 15 个有效来源（`failed` / `unreliable` 不占名额，方便补搜），最多核验 25 条 `central` 主张。核验哪 25 条由脚本排序决定，先按重要性再按来源质量，驱动者不能指定。这份清单只有一份：`verify open` 列出的就是 `verify done` 要的，`export` 和 `resume` 也读它。

## 封条与篡改

新账本的 `.key` 是带 `v2:` 的封条，罩住这次运行的八个文件：`angles.tsv` `sources.tsv` `fetch.tsv` `claims.tsv` `votes.tsv` `profile.tsv`、生成后不变的 `run.id` 和 `question.txt` 原文。旧封条仍按原格式读写、归档，但不能证明问题原文，也没有跨轮引用 ID。每次写入后脚本重算一遍；除 `init` 外的每个子命令动手前先核对，读和写一样。对不上就是账本被手改过：

```
LEDGER TAMPER: a ledger under … was edited by hand; …
HUMAN STOP: the research ledger of … was edited by hand; …
```

退出码 12。此时不要修账本，也不要删掉 `.key`：那只是把问题藏起来。照 `HUMAN STOP` 转告用户，在另一个目录开新的运行。

往手改过的账本里写（加角度、加来源、记抓取、加主张、投票）也是退出 12、带 `HUMAN STOP`，不写入——不是退出 1 的普通拒绝。

封条只罩上面这八个文件。同一棵树下的 `plan.md`（驱动者手写，见 [startup.md](startup.md#取默认与假设)）与 `docs/.local/evidence_providers.tsv`（脚本写的注册表，见 [给别的 skill 用](#给别的-skill-用)）不在封条范围内：手改它们不是篡改，也不会退出 12。

删掉 `.key` 不会让目录变回「没有运行」。`status` 会这么说，但 `init` 认得出那是一个没有封条却带着账本的目录：退出 2，点名里面有内容的文件，一行都不覆盖。想在这里重新开始，先把那个目录手工移走。只有 `init` 自己写到一半被打断时（目录在、封条没写成、账本是空的），它才接着把运行建完。

目录里没有运行（没 `init`，或运行已被 `archive` 移走）时，除 `init` 外的每个子命令同样退出 12：

```
no research run in <目录> (research_ctl.sh init <dir> "<question>" starts one)
HUMAN STOP: there is no research run in <目录>
```

照提示 `init`，或换到有运行的目录。没有哪条子命令会替你起一个，也没有哪条会一直等下去。

封条能挡住的是无意的改动：编辑器自动保存、一条写错地方的 `sed`、子代理越权写文件。它挡不住有意的伪造：驱动者和脚本是同一个系统用户，拿得到 `.key` 也能重算摘要。那属于其他规则管的事。

## 枚举矩阵

父目录的 `docs/.local/research-matrix/` 存对象×维度覆盖表，**不在**封条范围内（封条只罩单个 run 的 `research/`）。几个子 run 各自核验，汇总前用矩阵对账。

| 文件 | 一行是什么 | 谁写 |
|---|---|---|
| `spec.tsv` | `object\t名称` 或 `dimension\t名称` | `matrix init` |
| `cells.tsv` | `对象\t维度\t状态`（`r…/cNN` / `absent:<原因>` / `-`） | `matrix init` / `matrix bind` / `matrix absent` |

`matrix bind` 只接受 `lookup` 已确认的主张；找不到运行或未确认则拒绝。`matrix absent` 把格子标成「该对象没有这一维的文书」，原因至少 4 个非空白字符，且只能一行（原因里的换行会把格子表写坏，闸门从此退不出来）；不要用它回避能找到的原文。`matrix check` 发现仍为 `-` 的格子时退出 3（`MATRIX GATE`）。`absent` 算已结算；**绑定格子要算已结算，它指向的主张必须还能被 `lookup` 找到、并且仍是 `confirmed`**——格子表不在封条里，所以 `matrix check` 自己会把每条绑定引用重新查一遍，查不到就当没结算，退出 3。

## 给别的 skill 用


下游消费者读已核验的主张，不解析报告 Markdown。

**轻档**：`research_ctl.sh init <目录> "<问题>" light`。规则一样，只是预算小：最多 3 个角度、6 个来源、6 条被核验的 `central` 主张；两票一致即定、分歧才第 3 票不变。档位写进封条（`profile.tsv`），手改会退出 12；`status` 的 `profile` 行显示它。适合做别的工作的前置：下游只要几条硬依据，不要一篇完整调研。来源名额（6）是上限不是目标：每个角度有 1 到 2 个一手来源、`central` 主张攒到够用就停止抓取，多抓的来源核验时用不上，只多花一次抓取派发。轻档以 `verify done` 加 `export-refs` 收尾，**不要求写报告**（下游读账本，不读报告；只有要把调研交给人看时才写，并过 `report check`）。「来源池太薄」的提示按档位算：标准档可用来源 < 4 或有核对过引句的一手 / 二手来源 < 2 时提示，轻档只在可用来源 < 2 或没有一个这样的来源时提示。问题不是用户原话时（例如由规划推出来的外部事实），在问题前写明「转述：」，报告不做原话对照。

**导出**：`research_ctl.sh export <目录>`，`verify done` 条件未满足时退出 3（`VERIFY GATE`），通过后每条 `confirmed` 主张一行，制表符分隔：

| 列 | 内容 |
|---|---|
| 1 | 主张编号 `cNN` |
| 2 | 来源编号 |
| 3 | 来源定位符（网页是 URL，本地是 `repo:` / `file:` / `mcp:`） |
| 4 | 来源质量 |
| 5 | 引句核对：`ok` 或 `unchecked` |
| 6 | 独立性：`attested`（票里有两个**不同**的 `dispatch:dN`）、`single-dispatch`（票里只有一个 `dispatch:dN`：一张回执，不是两个人）、`self`（全是驱动者自投）、`mixed`（自投与派发回执混用）、`unattested`（至少一票无回执；旧空列也归此） |
| 7 | 主张 |
| 8 | 引句 |

已确认主张的独立性可能是 `attested` / `mixed` / `unattested` / `self`：`attested` 要求票里有两个**不同**的派发 id（同一个派发 id 给一条主张只能投一次，否则会被拒——那会把一个人洗成两个核验者）；`self` 是驱动者自投（宿主没有子代理时的降级路径，见 [verify.md](verify.md)），永远不是独立核验；`single-dispatch`（票里只有一个派发 id）定不了案，只出现在 `status` 的整轮 `independence` 行上。

**稳定引用**：`research_ctl.sh run <目录>` 返回活动运行 ID。`export-refs <目录>` 和 `lookup <目录> <run_id>/cNN` 都返回在原八列前加了运行 ID 的 TSV；前者导出活动账本，后者在活动账本或归档里定位已确认的主张，两者均检查封条和核验门禁。旧账本 `run` 显示 `legacy`，`export-refs` 不导出它。历史裸编号（如 `research c01`）不自动迁移；要先核对原主张，再重新核验、用完整引用。

**换问题**：一个目录同时只有一份活动账本。`research_ctl.sh archive <目录>` 将完好的账本移到 `docs/.local/backup/research-<run_id>/`，已有同名目标时不移动；旧账本仍按时间归档。归档后可在原目录 `init` 新问题，旧的完整引用仍指向原主张。同目录各操作共用一把有等待上限的锁，独立目录可并行。

**证据来源注册表**：目标项目的 `docs/.local/evidence_providers.tsv` 记本 skill 用的证据工具，一行一个工具，制表符分隔：

| 列 | 内容 |
|---|---|
| 1 | 工具名（`research`） |
| 2 | 该工具入口的绝对路径（`research_ctl.sh`） |

它由 `research_ctl.sh` 自己写（`init`、`export` / `export-refs`、`archive` 时更新），不是驱动者写的，也不在封条范围内。下游 skill 靠它找到产出这些证据的工具。路径是本 skill 的本地安装路径：skill 装到别的目录，路径就变了，下游别把它写死。

下游规则：只有 `attested` 可当「已独立核验」；`single-dispatch` / `self` / `mixed` / `unattested` 只能当排序线索。下游按 `attested` 判断即可，不要穷举匹配这几个标签——以后再加一个标签，穷举的消费者就会漏判。`attested` 的含义是：该主张的票里至少有两个**不同**的 dispatch id。id 是驱动者写进 `RESEARCH_VOTER` 的，脚本查不了 d1 与 d2 背后是不是真的两个子代理——「两个人各自核对过」只有人能查，见 [audit-run.md](audit-run.md)。引句核对 `unchecked` 的要在下游也标出。`status` 的 `independence` 行是整个运行的同一个判断（有任何 `unattested` 票则整轮为 `unattested`）。

