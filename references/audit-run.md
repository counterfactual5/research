本文件只讲 research 跑完后的抽查：投票人是否诚实、矩阵与报告有没有门禁没兜住的洞；规则本身见 [SKILL.md](../SKILL.md) 与 [verify.md](verify.md)。

做完一轮（尤其是刚改过账本规则或宿主环境之后），用这份短清单对账——不替代门禁，只抓「门禁过了但诚实性没过」的洞。

## 投票人

- [ ] 每张子代理票入账时带了 `RESEARCH_VOTER=dN`（或 `dispatch:dN`），与派发表里的 id 对得上
- [ ] 主线程自投票带了 `RESEARCH_VOTER=self`，没有漏设成 `unattested` 还装作独立核验
- [ ] `status` 的 `independence` 行与事实一致：`attested` / `self` / `mixed` / `unattested`（有任一未标注票则整轮是 `unattested`）
- [ ] 报告局限一节写明了自投 / 未标注票；`verify done` 与 `report check` 的 NOTE 对得上

## 主张与引句

- [ ] `clause` 只挂在 `primary` + 引句 `ok` 上，主张紧贴引句、无额外推论
- [ ] `central` 没有把条件从句、例外、版本限定写丢
- [ ] 引句 `unchecked` 的主张在局限里点名；下游引用时同样披露

## 矩阵（若用了）

- [ ] `matrix check` 无空格 `-`；刻意无文档的格子是 `absent:<理由>`，不是硬绑一条勉强相关的主张
- [ ] 绑定的 `run_id/cNN` 都能 `lookup`，且仍是 `confirmed`

## 报告

- [ ] 正文只用 `confirmed`；`unverifiable` 在局限、`refuted` 在附录；`unvetted` 旁证行写了「未核验」
- [ ] 拿不准时没有把「证据不足」一律打成 `refuted`（应是 `unverifiable`）
- [ ] 数字、单位与账本一致；`report check` 退出 0

## 轻量复测

改动投票人 / 独立性语义后，至少跑：

```bash
bash tests/run.sh '=research-ledger'
# 若动了下游消费者对 attested 的采纳：在那个仓库里跑它自己的相关测试组
```
