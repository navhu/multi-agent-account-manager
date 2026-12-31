#!/usr/bin/env bash
# 一键同步上游 ldjx7/multi-agent-account-manager 并保留 macOS 12 (Intel x86_64) 适配。
#
# 常用用法:
#   ./scripts/sync-upstream.sh                 # 同步上游 + 打适配补丁 + 本地预检 + 推送并触发云端构建
#   ./scripts/sync-upstream.sh --dry-run       # 只在本地合并和预检，不推送、不打 tag（验证用）
#   ./scripts/sync-upstream.sh --resume        # 手动解决完合并冲突并 commit 后继续后续流程
#   ./scripts/sync-upstream.sh --release-only  # 不同步上游，直接用当前代码打补丁、预检、发新版
#   ./scripts/sync-upstream.sh --tag v0.9.20-community  # 自定义 Release tag（需以 vX.Y.Z-community 结尾）

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

UPSTREAM_URL="https://github.com/ldjx7/multi-agent-account-manager.git"
UPSTREAM_REMOTE="upstream"
ORIGIN_REMOTE="origin"
FORK_OWNER="navhu"

DRY_RUN=0
RESUME=0
RELEASE_ONLY=0
CUSTOM_TAG=""
AUTO_YES=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --resume) RESUME=1; shift ;;
    --release-only) RELEASE_ONLY=1; shift ;;
    --tag) CUSTOM_TAG="${2:-}"; [[ -n "$CUSTOM_TAG" ]] || { echo "错误: --tag 需要一个参数"; exit 2; }; shift 2 ;;
    -y|--yes) AUTO_YES=1; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "未知参数: $1（可用 --help 查看帮助）"; exit 2 ;;
  esac
done

log()  { printf '\033[1;34m[同步]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[完成]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[注意]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[失败]\033[0m %s\n' "$*" >&2; exit 1; }

# ---------- 0. 环境检查 ----------
command -v git >/dev/null || die "未找到 git"
command -v python3 >/dev/null || die "未找到 python3"

# 优先使用 Node 22（nvm 已安装版本），否则回退到 PATH 中的 node
if [[ -d "$HOME/.nvm/versions/node" ]]; then
  NODE22_BIN="$(ls -d "$HOME/.nvm/versions/node"/v22*/bin 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -n "$NODE22_BIN" ]]; then
    export PATH="$NODE22_BIN:$PATH"
  fi
fi
command -v node >/dev/null || die "未找到 node，请确认 nvm 下已安装 Node 22"
NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
[[ "$NODE_MAJOR" -ge 20 ]] || die "Node 版本过低（当前 $(node -v)），需要 Node 20+（推荐 22+）"
log "使用 Node $(node -v)"

# 确保 origin 指向 navhu 的 fork
ORIGIN_URL="$(git remote get-url origin 2>/dev/null || true)"
if [[ "$ORIGIN_URL" != *"${FORK_OWNER}/multi-agent-account-manager"* ]]; then
  die "当前 origin ($ORIGIN_URL) 不是 ${FORK_OWNER} 的 fork，为避免误推请检查 git remote -v"
fi

# ---------- 1. 工作区状态与合并阶段 ----------
if [[ "$RESUME" -eq 1 ]]; then
  log "从手动解决冲突后继续..."
  if [[ -n "$(git status --porcelain)" ]]; then
    git add -A
    git commit -m "chore: resolve upstream merge conflicts for Intel macOS 12" || true
  fi
  if git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
    die "仍处于未完成的合并状态，请先手动解决冲突并 git commit"
  fi
elif [[ "$RELEASE_ONLY" -eq 0 ]]; then
  [[ -z "$(git status --porcelain)" ]] || die "工作区有未提交的修改，请先 commit 或 git stash 后再运行本脚本（当前分支: $(git branch --show-current)）"

  git checkout main 2>/dev/null || git checkout -B main
  git fetch "$ORIGIN_REMOTE" main
  # 合并 origin/main 上可能由仓库机器人自动产生的提交（如 README 赞助商同步）
  if ! git merge-base --is-ancestor origin/main HEAD; then
    log "合并 origin/main 上的远程新提交..."
    git merge --no-edit origin/main
  fi

  # 配置 upstream 远程仓库
  if ! git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
    log "添加上游远程仓库 $UPSTREAM_URL"
    git remote add "$UPSTREAM_REMOTE" "$UPSTREAM_URL"
  fi
  log "拉取上游最新代码..."
  git fetch "$UPSTREAM_REMOTE" main

  UPSTREAM_HEAD="$(git rev-parse "${UPSTREAM_REMOTE}/main")"
  LOCAL_HEAD="$(git rev-parse HEAD)"
  MERGE_BASE="$(git merge-base HEAD "${UPSTREAM_REMOTE}/main")"

  if [[ "$UPSTREAM_HEAD" == "$LOCAL_HEAD" ]]; then
    log "本地 main 已与上游 main 一致，无需合并（将继续检查补丁与发布）"
  elif [[ "$UPSTREAM_HEAD" == "$MERGE_BASE" ]]; then
    log "上游 main 没有新的提交，无需合并（将继续检查补丁与发布）"
  else
    BACKUP_TAG="backup/pre-sync-$(date +%Y%m%d-%H%M%S)"
    git tag "$BACKUP_TAG" HEAD
    ok "已创建本地备份标签 ${BACKUP_TAG}（如需回滚：git reset --hard ${BACKUP_TAG}）"

    UPSTREAM_VERSION="$(git show "${UPSTREAM_REMOTE}/main:src-tauri/tauri.conf.json" | python3 -c 'import sys,json; print(json.load(sys.stdin)["version"])')"
    log "开始合并上游 main（上游版本 v${UPSTREAM_VERSION}）..."
    set +e
    git merge --no-ff "${UPSTREAM_REMOTE}/main" -m "chore: merge upstream main into Intel macOS 12 fork"
    MERGE_EXIT=$?
    set -e
    if [[ "$MERGE_EXIT" -ne 0 ]]; then
      warn "合并上游时出现冲突，需要你确认以下文件："
      git diff --name-only --diff-filter=U | sed 's/^/    - /'
      cat <<EOF

请按以下步骤处理：
  1. 编辑上面的冲突文件，解决 <<<<<<< / ======= / >>>>>>> 标记。
     注意保留 macOS 12 适配项：
       - minimumSystemVersion 保持 "12.0"
       - manager.json 的 permissions 包含 "notification:default"
       - updater.rs 的 GitHub 更新地址保持指向 ${FORK_OWNER}
     （脚本下一步也会自动重新打这些补丁，所以冲突文件里保留哪边逻辑合适即可）
  2. 执行 git add -A && git commit 完成合并提交
  3. 重新运行本脚本：./scripts/sync-upstream.sh --resume

如果想放弃这次合并恢复原状：git merge --abort
EOF
      exit 1
    fi
    ok "上游合并成功（无冲突或已自动合并）"
  fi
fi

# ---------- 2. 重新应用并校验 macOS 12 适配补丁 ----------
log "应用/检查 macOS 12 适配补丁..."
python3 - "$FORK_OWNER" <<'PY'
import glob, json, re, sys

fork_owner = sys.argv[1]
changed = []

# 1) 最低系统版本 -> 12.0
p = "src-tauri/tauri.conf.json"
with open(p, encoding="utf-8") as f:
    conf = json.load(f)
mac = conf.setdefault("bundle", {}).setdefault("macOS", {})
if mac.get("minimumSystemVersion") != "12.0":
    mac["minimumSystemVersion"] = "12.0"
    changed.append(f"{p}: minimumSystemVersion=12.0")
with open(p, "w", encoding="utf-8") as f:
    json.dump(conf, f, indent=2, ensure_ascii=False)
    f.write("\n")

# 2) notification:default 权限
p = "src-tauri/capabilities/manager.json"
with open(p, encoding="utf-8") as f:
    cap = json.load(f)
perms = cap.setdefault("permissions", [])
if "notification:default" not in perms:
    perms.append("notification:default")
    changed.append(f"{p}: +notification:default")
with open(p, "w", encoding="utf-8") as f:
    json.dump(cap, f, indent=2, ensure_ascii=False)
    f.write("\n")

# 3) updater.rs 更新源指向 fork（只替换检查更新相关常量，不动社区群二维码/感谢页 URL）
p = "src-tauri/src/updater.rs"
s = open(p, encoding="utf-8").read()
urls = [
    "https://github.com/ldjx7/multi-agent-account-manager/releases/latest/download/latest.json",
    "https://github.com/ldjx7/multi-agent-account-manager/releases/latest/download/latest-community.json",
    "https://api.github.com/repos/ldjx7/multi-agent-account-manager/releases/latest",
    "https://api.github.com/repos/ldjx7/multi-agent-account-manager/releases?per_page=20",
    "https://github.com/ldjx7/multi-agent-account-manager/releases",
]
for u in urls:
    fork_u = u.replace("ldjx7", fork_owner, 1)
    if u in s and fork_u not in s:
        s = s.replace(u, fork_u, 1)
        changed.append(f"{p}: updater URL -> {fork_owner}")
open(p, "w", encoding="utf-8").write(s)

# 4) 已知安全的后行断言改写：proxy_geo.ts 中 (?<![a-zA-Z]) -> (^|[^a-zA-Z])
p = "src/proxy_geo.ts"
s = open(p, encoding="utf-8").read()
s2, n = re.subn(r"\(\?<!\[a-zA-Z\]\)", r"(^|[^a-zA-Z])", s)
if n:
    open(p, "w", encoding="utf-8").write(s2)
    changed.append(f"{p}: 自动改写 {n} 处 (?<![a-zA-Z])")

print("补丁变更: " + ("; ".join(changed) if changed else "全部已是适配状态，无需修改"))
PY

# 检查云端 workflow 同时支持 v*-community（兼容应用内更新版本号解析）和旧的 intel-v*
WF_FILE=".github/workflows/intel-macos12.yml"
if [[ -f "$WF_FILE" ]]; then
  if ! grep -q '"v\*-community"' "$WF_FILE"; then
    log "更新云端 workflow 标签触发规则以包含 v*-community"
    python3 - "$WF_FILE" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = s.replace('tags: ["intel-v*"]', 'tags: ["intel-v*", "v*-community"]')
open(p, "w", encoding="utf-8").write(s)
PY
  fi
else
  die "缺少云端构建工作流 $WF_FILE，请从备份或 git 历史恢复"
fi

# 如果打补丁后有未提交改动，先提交
if [[ -n "$(git status --porcelain)" ]]; then
  git add -A
  git commit -m "chore: re-apply macOS 12 compatibility patches after upstream sync"
fi

# ---------- 3. 本地快速预检（前端编译 + macOS 12 JSC 语法检查） ----------
log "运行本地预检（TypeScript + Vite 构建，约 10~60 秒）..."
if [[ ! -d node_modules ]] || [[ package-lock.json -nt node_modules/.package-lock.json ]]; then
  npm ci --no-audit --no-fund
fi
npm run build

log "使用 macOS 12 系统 JavaScriptCore 检查打包产物语法..."
JSC="/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"
[[ -x "$JSC" ]] || die "未找到系统 jsc: $JSC"

python3 - "$JSC" <<'PY'
import glob, subprocess, sys

jsc = sys.argv[1]
bundles = sorted(glob.glob("dist/assets/index-*.js"))
if not bundles:
    sys.exit("错误: 未找到 dist/assets/index-*.js 构建产物")

failed = False
for b in bundles:
    text = open(b, encoding="utf-8").read()
    for token in ("(?<!", "(?<="):
        pos = text.find(token)
        if pos != -1:
            print(f"错误: {b} 仍包含不支持的正则后行断言 {token}:")
            print("  上下文:", text[max(0, pos - 60):pos + 80])
            failed = True

    # jsc 模块解析：语法 OK 时通常会在运行阶段抛 ReferenceError（document 等浏览器全局对象不存在）
    proc = subprocess.run([jsc, "-m", b], capture_output=True, text=True, timeout=30)
    out = (proc.stdout + "\n" + proc.stderr).strip()
    first_lines = "\n".join(out.splitlines()[:3])
    if "SyntaxError" in first_lines:
        print(f"错误: macOS 12 WebKit 语法检查未通过 ({b}):")
        print(first_lines)
        failed = True

if failed:
    print("\n预检失败！为避免白屏，未推送代码或触发云端构建。")
    print("请用 AI 或手动修复上面列出的正则/JS 语法问题后重新运行本脚本。")
    sys.exit(1)

print("JSC 语法与正则预检通过（无后行断言残留、无 SyntaxError）")
PY
ok "本地预检全部通过"

# ---------- 4. 确定版本与 Tag ----------
APP_VERSION="$(python3 -c 'import json; print(json.load(open("src-tauri/tauri.conf.json"))["version"])')"
DEFAULT_TAG="v${APP_VERSION}-community"
TAG="${CUSTOM_TAG:-$DEFAULT_TAG}"

if [[ "$TAG" == intel-v* ]]; then
  warn "建议 tag 使用 v${APP_VERSION}-community 格式，这样应用内「检查更新」才能正确识别新版本号"
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
  ok "Dry-run 完成：代码已在本地合并、打好补丁并通过预检，未执行 push / 打 tag。"
  log "确认无误后正式同步发布可执行：./scripts/sync-upstream.sh"
  exit 0
fi

# 推送 main
log "推送 main 到 GitHub Fork ($ORIGIN_REMOTE)..."
git push "$ORIGIN_REMOTE" main

# 检查 tag 是否已存在于远程
if git ls-remote --exit-code --tags "$ORIGIN_REMOTE" "refs/tags/$TAG" >/dev/null 2>&1; then
  die "标签 $TAG 在远程已存在。请换版本号或用 --tag v${APP_VERSION}-community-2 指定（注意 vX.Y.Z-community-2 同样可被应用内识别为预发布版本）"
fi

if [[ -z "$(git tag -l "$TAG")" ]]; then
  git tag -a "$TAG" -m "Intel macOS 12+ build $TAG"
fi
log "推送标签 $TAG 触发云端构建..."
git push "$ORIGIN_REMOTE" "$TAG"

ok "已触发 GitHub Actions 云端构建！"
if command -v gh >/dev/null 2>&1; then
  sleep 3
  RUN_URL="$(gh run list --repo "${FORK_OWNER}/multi-agent-account-manager" --workflow intel-macos12.yml --limit 1 --json url --jq '.[0].url' 2>/dev/null || true)"
  [[ -n "$RUN_URL" ]] && log "构建进度: $RUN_URL"
fi
cat <<EOF

后续步骤（约 20 分钟自动完成）：
  1. 云端编译完成后会自动创建 Release，版本为 $TAG
  2. 安装新版两种方式任选其一：
     - 在应用内点击「检查更新」自动下载安装（更新源已指向你的仓库）
     - 或手动下载 DMG 覆盖 /Applications/叠号.app（账号数据保留）
EOF
