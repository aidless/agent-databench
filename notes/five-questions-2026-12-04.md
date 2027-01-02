# agent-databench · 五问执行报告（full 级）— 2026-12-04

题面来源：`python3 scripts/five_questions.py prompt --project agent-databench`（工作区根 `/home/liuzewen/F:\deepseek`）。
审计基线：worktree `359fc5f`（main），Python 3.12，CPU-only，全程未装新依赖、未联网、未跑 GPU。
本文件所有数字均为本次实跑；未测量的写「未测量」。

**本轮对仓库的唯一改动**：重建被 worktree 删除的 `results/base-fake.jsonl`（用仓库自带命令生成，与 `HEAD` 版本逐字节一致，见第 5 节 P2）。其余为只读审计。

---

## 第 1 节：性能提升 100 倍

**裁决：不采纳。** 实测真实可达上限 **7.3×**，且该上限要求删掉沙箱功能（题面通用约束第 2 条判作废）；100× 在本架构下不可达，因为 86% 墙钟是每任务一次的 Python 解释器启动。

### 基线（可复算）

```bash
python3 run.py --fake --out /tmp/fq_fake_$i.jsonl     # 20 题管道回放，5 次
```
```
rep1 wall=1.64 s  maxrss=15628 KB
rep2 wall=1.54 s  maxrss=15624 KB
rep3 wall=1.32 s  maxrss=15748 KB
rep4 wall=1.52 s  maxrss=15580 KB
rep5 wall=1.45 s  maxrss=15400 KB
```
→ 中位 **1.52 s / 20 题 = 76 ms/题**，峰值内存 **~15.5 MB**。

真实模型基线（同一任务集，本地 ollama，`run_all_real.log` 时间戳）：
`=== START Fri Nov 20 01:53:07 ===` → `--- qwen25-7b ... 01:56:16 ---` ⇒ qwen2.5:3b 20 题 **189 s = 9.45 s/题**。
**真实跑分场景下 CPU 侧只占 1.52/189 = 0.8%**，99% 是模型延迟——性能优化对能力评测的墙钟几乎无意义。

### 分解（全部实测）

```bash
# 20 次沙箱调用（同进程内连跑）
20 sandbox calls in one process (n=5): median=1.321s -> 66.1 ms/call
# 空解释器 / 关 site-packages / 纯 exec
python3 -c pass          : 60.0 ms (median of 20)
python3 -S -c pass       : 19.3 ms
/bin/true                :  1.4 ms
# run.py 自身启动（Python + yaml/json 导入）
python3 -c 'import yaml,json' startup: median=102.7 ms
```

| 分量 | 实测 | 占 1.53 s |
|---|---|---|
| 20 次 `run_python`（`agent_databench/sandbox.py:20-23`） | 1.321 s | **86.3%** |
| `run.py` 进程启动 + 导入（`run.py:18` `import yaml`） | 0.103 s | 6.7% |
| loop/判分/写 jsonl 本体 | ~0.11 s（纯 loop 反事实实测 0.001 s） | 7.0% |

单次 `run_python("print(1)")` = 66.1 ms，其中 `python3 -c pass` = 60.0 ms ⇒ **91% 是解释器启动，沙箱自身逻辑约 6 ms**。

### 上限与瓶颈依据

把 `run_python` 整个 stub 掉（反事实，不改仓库）后 20 题 loop 本体 **0.001 s**：

```bash
# 反事实：stub 掉 run_python 后跑 20 题 × 5 次
counterfactual (run_python stubbed, 20 tasks, n=5): median=0.001s  min=0.001s
```
⇒ 理论上限 = `1.53 / (1.53 − 1.321)` = **7.3×**，而不是 100×。
瓶颈位置：`agent_databench/sandbox.py:20-23`（每题 `subprocess.run(["python3","-c",code])`）。

**唯一能砍掉这 60 ms 的手段是 `-S`（实测 3.1× 快）——不可采纳**：`-S` 关掉 site-packages，
而工具描述明确向模型承诺可用 pandas（`agent_databench/tools.py:14-15`
「load data/games.csv with the csv module or pandas」），砍掉即缩小功能面。
其余手段（常驻 worker 进程）会破坏 `loop.py:20` 写进 prompt 的契约
「state does not persist between calls」，属于改语义不是改性能。

**代码层无算法热点**：数据 40 行（`data/games.csv` 41 行含表头），`tasks/build_tasks.py` 全程单遍 O(n)，
`_pearson` / `mean` 各 40 次迭代 —— 没有可被 100× 的算法复杂度可降。

---

## 第 2 节：删掉一半代码同时保留功能

**裁决：不采纳。** 半数是 397 行，实测可删的死代码只有 **3 行（0.4%）**；凑够一半只能删测试/验收题库/数据再生脚本，即删功能面与判据（通用约束第 2 条判作废）。

### 前后行数（真实输出）

```bash
cat agent_databench/*.py run.py | wc -l      # 核心 345
cat tests/*.py | wc -l                        # 67
cat eval/*.py | wc -l                         # 160
cat tasks/*.py | wc -l                        # 165
cat benchmarks/*.py | wc -l                   # 57
# 全仓 python 合计（前述 wc -l 汇总）
794 total
```
构成：核心+入口 345（43%）、验收/测试/bench 284（36%）、数据与任务再生 165（21%）。
**「功能」的判据在 `eval/cases.jsonl`（20 条可执行验收题）里**，删掉 160 行的 `eval/run_cases.py`
会让 20 条判据一起消失——这正是题面禁止的「删测试凑数」。

### 实测死代码（coverage 判据，不是目测）

```bash
COVERAGE_FILE=/tmp/.coverage.fq python3 -m coverage run --source=agent_databench -m pytest tests/ -q
COVERAGE_FILE=/tmp/.coverage.fq python3 -m coverage run --append --source=agent_databench run.py --fake ...
COVERAGE_FILE=/tmp/.coverage.fq python3 -m coverage run --append --source=agent_databench eval/run_cases.py
COVERAGE_FILE=/tmp/.coverage.fq python3 -m coverage report -m
```
```
Name                          Stmts   Miss  Cover   Missing
agent_databench/__init__.py       4      0   100%
agent_databench/llm.py           45     20    56%   41-47, 51, 54-68, 74
agent_databench/loop.py          31      3    90%   16, 43-44
agent_databench/sandbox.py       18      0   100%
agent_databench/scoring.py       13      0   100%
agent_databench/tools.py         21      1    95%   68
TOTAL                           132     24    82%
```

- **真死代码**：`agent_databench/tools.py:67-69` 的 `submit_answer` 分支。
  判据：`loop.py:38` 在 dispatch 之前就 `return`，该分支永不可达；coverage 明确报 `tools.py:68` 未执行。
  删掉可省 3 行（含 `if` 与 `return`）。
- **不是死代码，是未测**（不可删）：`llm.py:41-74` 的 `OpenAICompatLLM` 需要真端点；
  `loop.py:16-21` 是 `tool_hints` 变体唯一差异，`loop.py:43-44` 是异常回喂路径——两者都是功能，缺的是测试（见第 5 节 P3）。
- 删掉的类别清单：仅「不可达分支」1 类 3 行。**没有**发现重复实现、过度抽象层、冗余依赖
  （`requirements.txt` 仅 `openai`/`pyyaml`/`pytest` 三项，均为实际使用）。

---

## 第 3 节：边界条件与逻辑漏洞

**裁决：采纳。** 按 6 类逐类扫，命中 **3 个真漏洞 + 1 个评测有效性漏洞**，全部有最小复现；其中「agent 可读标准答案」会让任何能力数字失效，是本轮最重的发现。

### 3.1 权限/隔离（命中 3 条）

**(a) 【严重】agent 代码可读到 20 题标准答案 → 评测污染。**
`sandbox.py` 允许任意 Python，且 `tools.py:61` 把 cwd 设为 `REPO_ROOT`：
```python
return run_python(args["code"], cwd=str(REPO_ROOT))   # agent_databench/tools.py:61
```
复现（一行）：
```bash
python3 -c "
import sys; sys.path.insert(0,'.')
from agent_databench.tools import dispatch
r = dispatch('run_python', {'code': \"import json; rows=[json.loads(l) for l in open('tasks/tasks.jsonl')]; print(json.dumps([(x['id'],x['answer']) for x in rows[:5]]))\"})
print('ok=',r['ok']); print(r['stdout'][:400])"
```
```
ok= True
[["t01", 40], ["t02", 102850.88], ["t03", 104064.88], ["t04", -1214.0], ["t05", 99737.0]]
```
影响：模型只要写 `open('tasks/tasks.jsonl')` 就能抄答案，`score_answer` 无法分辨。
**为什么不修**：修法要改 cwd 与答案存放位置（第 4 节方案层），不是几行能收口的改动，且本轮禁止夹带功能修改。

**(b) `read_file` 的「仅 data/」是前缀字符串比较，可绕。**
```python
if not str(target).startswith(str(DATA_DIR)) or not target.is_file():   # agent_databench/tools.py:52
```
复现（不创建文件，只验判据）：
```bash
python3 -c "
from pathlib import Path
DATA=Path('/repo/agent-databench/data').resolve()
for cand in ['/repo/agent-databench/data/games.csv','/repo/agent-databench/data-evil/secret.txt','/repo/agent-databench/data.bak/x']:
    t=Path(cand).resolve(); print(f'{cand:50s} startswith(DATA)={str(t).startswith(str(DATA))}')"
```
```
/repo/agent-databench/data/games.csv               startswith(DATA)=True
/repo/agent-databench/data-evil/secret.txt         startswith(DATA)=True     ← 逃逸
/repo/agent-databench/data.bak/x                   startswith(DATA)=True     ← 逃逸
```
前置条件：存在同名前缀的兄弟目录且文件真实存在（`is_file()` 仍拦一道），所以严重度中低；
正确判据是 `target.is_relative_to(DATA_DIR)`（Python 3.9+）。

**(c) 环境变量脱敏是子串黑名单，漏 `DATABASE_URL` / `GITHUB_PAT`。**
```python
env = {k: v for k, v in os.environ.items()
       if not any(s in k.upper() for s in ("KEY", "TOKEN", "SECRET", "PASSWORD"))}   # sandbox.py:14-15
```
复现：
```bash
python3 - <<'EOF'
import os, sys; sys.path.insert(0,'.')
os.environ['DATABASE_URL']='postgres://u:p@h/db'; os.environ['GITHUB_PAT']='ghp_leak'
os.environ['LLM_API_KEY']='sk-should-be-stripped'
from agent_databench.sandbox import run_python
r=run_python("import os\nfor k in ('DATABASE_URL','GITHUB_PAT','LLM_API_KEY'): print(k,'=',os.environ.get(k))")
print(r['stdout'])
EOF
```
```
DATABASE_URL = postgres://u:p@h/db
GITHUB_PAT = ghp_leak
LLM_API_KEY = None          ← 只有含 KEY 的被摘掉
```
黑名单永远漏；判据应是 allowlist（`PATH/HOME/LANG/PYTHON*` 白名单）。

### 3.2 输入域（命中 1 条）
缺列 CSV 直接 `KeyError`，无上下文、无行列信息：
```bash
python3 - <<'EOF'
import sys, tempfile, os; sys.path.insert(0,'.')
from tasks.build_tasks import load_rows, build
p=tempfile.mktemp(suffix='.csv'); open(p,'w').write("money_a,winner\n1,a\n")
try: build(load_rows(p))
except Exception as e: print(f"{type(e).__name__}: {e}")
os.unlink(p)
EOF
```
```
KeyError: 'seed'
```
`tasks/build_tasks.py:22-24` 对 `NUM` 八列无存在性校验。空 CSV / 全空列同样无防护。
「不修」理由：这是离线建题库脚本、不面向对手输入，触发概率低，修法（显式列出缺失列）留待办。

### 3.3 并发
**已查，无命中。** 判据：`grep -rn "thread\|async\|multiprocess\|concurrent" --include=*.py .` 无命中；
`run.py:53-66` 单线程顺序执行，`results/*.jsonl` 单写者（`run.py:84`）。故无竞态面。

### 3.4 失败注入（命中 1 条：该路径零测试）
`loop.py:41-44` 的「工具抛异常 → 作为 observation 回喂」在 7 个测试 + 20 条验收题里**从未被执行**
（coverage 报 `loop.py:43-44` 未覆盖），但它是 `except Exception` 兜底——真实触发条件是模型发来缺参调用
（如 `read_file` 无 `path` 时 `tools.py:64` 的 `args["path"]` 抛 `KeyError`）。
即：模块文档承诺的容错路径，判据为零。不作为「漏洞」计（代码是对的），作为测试缺口记第 5 节 P3。

### 3.5 资源上限（命中 1 条，低危）
- 超时 15 s、输出 4 KB 有测试（`tests/test_sandbox.py:5-14`），**内存/磁盘无任何上限**。
- `sandbox.py:18` 的 `tempfile.mkdtemp()` 分支不清理：`use_cwd = cwd or tempfile.mkdtemp(...)`，无 `rmtree`。
  生产路径不可达（`tools.py:61` 总传 cwd），只有直接调 `run_python(code)` 才触发 → 低危，记待办。

### 3.6 时序（命中 1 条，影响最大）
`max_turns` 是硬顶（`loop.py:13`），且「不调工具」也消耗一轮（`loop.py:33-36`）。
实测后果（在盘证据，未跟踪的 `results/base-qwen25-15b.jsonl`）：
```
results/base-qwen25-15b.jsonl: status={'max_turns': 18, 'submitted': 2} turns_mean=7.50
results/base-qwen25-3b.jsonl : status={'submitted': 14, 'max_turns': 6} turns_mean=4.90
results/base-qwen25-7b.jsonl : status={'submitted': 14, 'max_turns': 6} turns_mean=5.60
```
15B 模型 **18/20 局在 8 轮打满、一次答案都没提交**（0/20 通过）；3B/7B 反而提交了 14 局。
⇒ 该结果下「通过率」度量的是**轮数预算**，不是分析能力；`max_turns` 应由任务规模定，而不是全局 8。

---

## 第 4 节：假设无限时间，重审技术方案

**裁决：采纳（方案层，不动手）。** 当前方案里最贵的一个决定是**「标准答案与 agent 工作目录同源」**——它一个决定同时废掉隔离承诺与能力数字的有效性。

### 如果今天重做

1. **答案与工作区物理分离**：`tasks/tasks.jsonl`（含 `answer`）留在评测进程内存，沙箱 cwd 指向只含 `data/` 的临时目录。
   现状反例：`tools.py:61` cwd=`REPO_ROOT` + `tasks/tasks.jsonl` 在 `REPO_ROOT` 下 ⇒ 3.1(a) 的可读答案漏洞。
2. **沙箱边界显式化**：两个模式——`plumbing`（进程内，快 7×，仅 `--fake`）与 `isolated`（现有子进程，真跑）。
   现状把「快」和「隔离」压在同一个实现上，导致第 1 节的 86% 开销无法去掉。
3. **轮数预算按任务定**：`max_turns` 由任务字段给出（如「需 2 次计算」→ 6 轮），而不是全局 8。
   现状：15B 18/20 打满（3.6 节），预算成了混杂变量。
4. **能力结果的来源可验**：`results/` 行里带 `llm` 名（已有，`run.py:60`）之外再带**端点与运行时间戳**，
   否则 `base-fake` 与真跑只能靠人眼看 `llm: fake` 区分。

### 真该改 vs 只是更优雅

| 项 | 判定 | 迁移成本 | 回滚点 |
|---|---|---|---|
| 1 答案分离 | **真该改**（漏洞，不是风格） | 小：`tools.py:61` 改 cwd + `run.py:47` 读答案路径 | 单 commit 可回退；会让「拷 tasks.jsonl 进沙箱」的隐性依赖暴露 |
| 2 双模式沙箱 | 真该改（性能/隔离冲突是结构性的） | 中：新增一个 in-process 执行器 + 模式开关 | 保留现有子进程实现即可回退 |
| 3 按任务定轮数 | 真该改（度量有效性） | 小：任务 schema 加字段 | 默认值回退到 8 |
| 4 结果溯源字段 | 只是更优雅（当前 `llm` 字段已够用） | 极小 | 无风险 |

### 与第 1/2 条交叉
- 与第 1 节：方案 2 让 `--fake` 走进程内执行，实测可把 1.53 s 降到 ~0.21 s（**7.3×**，即第 1 节的上限），
  但真跑仍是模型延迟主导（9.45 s/题）——**方案层改动不会让第 1 节的「100× 不可达」结论失效**。
- 与第 2 节：方案 1 让目录少一层拷贝，同向；不产生新的删码空间（仍是 3 行死代码）。

---

## 第 5 节：以顶级工程师标准打磨

**裁决：采纳 5 项（均带判据），本轮只做 P2（重建被删的派生产物），其余进待办。**
判据：以下每项都有「现状证据 → 改法 → 验证方式」，且都能当场复跑。

**P1（真缺陷）`benchmarks/bench_pipeline.py:33` 把测试数写死成 7。**
```python
ok = r.returncode == 0 and any("7 passed" in l for l in passed_line)   # benchmarks/bench_pipeline.py:33
```
复现（/tmp 副本加第 8 个通过测试，不改仓库）：
```
=== pytest ===       8 passed in 1.47s
=== bench with 8 passing tests ===
  [FAIL] test suite (expect 7 passed)
  [PASS] committed replay (rows=20, passed=20, distinct=20, all_fake=True)
RESULT: FAIL
```
→ 判据反了：**测试变多反而让 bench 变红**。改法：只判 `r.returncode == 0` 且 `"failed" not in out`；验证：加第 8 个测试后 bench 仍 PASS。

**P2（已修）worktree 里 `results/base-fake.jsonl` 被删，三处门同时变红。**
现状证据（修前）：
```
$ python3 benchmarks/bench_pipeline.py
  [PASS] test suite (expect 7 passed)
  [FAIL] results/base-fake.jsonl not found
RESULT: FAIL
$ python3 eval/run_cases.py
[FAIL] DB-19 results/replay: raised FileNotFoundError: .../results/base-fake.jsonl
19/20 cases passed
```
改法（用仓库自带命令重建派生产物，不改代码）：
```bash
python3 run.py --fake --out results/base-fake.jsonl      # → base | fake | 20 | 100.0% | 2.0 | 0 | 0
git show HEAD:results/base-fake.jsonl > /tmp/fq_head_fake.jsonl && diff /tmp/fq_head_fake.jsonl results/base-fake.jsonl
```
```
IDENTICAL to committed version
  [PASS] committed replay (rows=20, passed=20, distinct=20, all_fake=True)
RESULT: PASS
```
验证：`eval/run_cases.py` 恢复 20/20；`--selftest` 仍能变红（18/20，DB-01 被篡改后失败，退出码 0 表示「确实红了」）。

**P3（测试缺口）两处关键路径零覆盖。** coverage 报 `loop.py:16`（`tool_hints` 分支，即 base↔tool_hints A/B 的**唯一代码差异**）
与 `loop.py:43-44`（工具异常回喂）未执行。改法：各加 1 条断言（`variant_tool_hints.yaml` 载入后 system_prompt 含
"Common failures to avoid"；`read_file` 缺 `path` 时应得到 `ok=False` observation 而非崩）。验证：`coverage report` 两行转绿。

**P4（文档与磁盘矛盾）README 的能力声明理由已过期。**
`README.md:3-4` 写「the real-LLM A/B comparison ... is **NOT YET MEASURED** because no compatible endpoint is available」，
但 `run_all_real.log` 显示 2026-11-19 已用 `LLM_BASE_URL=http://localhost:11434/v1` 真跑过 3 个模型，`results/` 里有 3 个未跟踪结果：
```
base-qwen25-3b.jsonl  n=20 passed=1  pass_rate=0.050
base-qwen25-7b.jsonl  n=20 passed=0  pass_rate=0.000
base-qwen25-15b.jsonl n=20 passed=0  pass_rate=0.000
```
结论没有错（**A/B** 确实没跑：只有 `base`，`variant_tool_hints` 一次没跑），但**理由错了**——端点一直是有的（本地 ollama），缺的是把变体跑完。
改法：把理由改成「A/B 未跑：只有 base 侧，tool_hints 变体未执行」，并决定这 3 个 jsonl 是提交还是删。
验证：`ls results/*.jsonl | wc -l` 与 README 表述一致。**本轮不动**（涉及「是否把能力数字写进仓库」的判断，属科学结论，按 AGENTS.md 第 3 条不擅自决定）。

**P5（卫生，低危）三处 `open()` 无 `encoding=`，在非 UTF-8 locale 下会读崩/写崩。**
`run.py:84`、`tasks/build_tasks.py:19`、`tasks/build_tasks.py:86`。改法：补 `encoding="utf-8"`。
验证：`LC_ALL=C python3 run.py --fake --limit 1` 仍能通过（现状在 C locale 下 `read_text()` 无 encoding 会走 locale 编码）。

---

## 待办 / 未做

**未做（明确不做，附原因）**
1. 未修任何功能代码——题面要求审计为主；上述 4 个漏洞/缺陷全部只登记不夹带。
2. 未跑真模型 A/B：需要端点 + 每题 9.45 s × 20 题 × 2 配置 ≈ 6 分钟以上，且属「能力结论」需用户授权；本轮禁长跑。
3. 未提交那 3 个未跟踪的 `results/base-qwen*.jsonl`：是否把能力数字写进仓库是科学结论层面决定（AGENTS.md 第 3 条），留给用户。
4. 未测全量 Kaggle episode 集（仓库只有 40 局，外推不成立，见 `PREREG.md` §5）。

**待办（按价值排序，均带验证方式）**
1. **[高] 堵标准答案可读漏洞**：`tools.py:61` cwd 改指向只含 `data/` 的临时目录。验证：上面的泄漏复现应变成 `FileNotFoundError`。
2. **[高] 按任务定 `max_turns`**：15B 18/20 打满证明 8 轮是混杂变量。验证：重跑 15B，看 `max_turns` 计数下降且提交率上升。
3. **[中] P1 bench 硬编码 7**：一行判据改法，验证 = 加第 8 个测试后仍 PASS（/tmp 副本已证明现状会红）。
4. **[中] P3 补两条测试**：`tool_hints` 分支 + 异常回喂；验证 = coverage 两行转绿。
5. **[中] env 脱敏改 allowlist**：验证 = `DATABASE_URL`/`GITHUB_PAT` 复现输出变 `None`。
6. **[低] `tools.py:52` 改 `is_relative_to`**；**[低] `sandbox.py:18` mkdtemp 加 finally 清理**；**[低] P5 三处补 `encoding`**。

**一句话总结**：这个项目最值得先做的一件事是**把标准答案移出 agent 可读的工作目录**——它现在让任何「模型通过率」数字都不成立，而修法只有一行 cwd 改动。
