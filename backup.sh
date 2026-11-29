#!/bin/bash
# hermes-backup-daily.sh — 增量备份 knowledge/skills/memories 到 GitHub
#
# 用法:
#   bash ~/hermes/scripts/hermes_backup.sh          # 手动跑
#   由 cron 以 no_agent 脚本模式调用（不消耗 LLM 额度）
#
# cron 模式下 stdout 会被原样投递给老公，所以：
#   详细输出 → 写日志文件
#   stdout  → 只留一行摘要（空 = 静默，不打扰）
set -e

LOG=~/.hermes/logs/backup.log
mkdir -p "$(dirname "$LOG")"
# 详细输出（含 git push 的 remote warning）全部进日志文件，
# 不经过 stdout —— cron 模式会把 stdout 原样投递给老公。
exec 3>&1 1>"$LOG" 2>&1

summary() { echo "$1" >&3; }

cd ~

# 1. 从 live 目录打tar包，排除嵌套 .git
#    动态枚举 profiles（default 在 Termux 上不存在）
TAR_SRCS=".hermes/knowledge .hermes/skills .hermes/memories"
for profile_dir in .hermes/profiles/*/; do
  profile=$(basename "$profile_dir")
  for subdir in skills memories; do
    if [ -d "$profile_dir/$subdir" ]; then
      TAR_SRCS="$TAR_SRCS .hermes/profiles/$profile/$subdir"
    fi
  done
done
[ -d .hermes/hermes-agent/skills ] && TAR_SRCS="$TAR_SRCS .hermes/hermes-agent/skills"
[ -d .hermes/knowledge/skills ] && TAR_SRCS="$TAR_SRCS .hermes/knowledge/skills"

# NOTE: tar exits 2 with "file changed as we read it" when a source dir is
# written concurrently (e.g. skills updated mid-run). That is benign — the
# archive is still valid — but `set -e` would abort the whole script before
# the git steps. Hence: run tar without aborting on its exit code, but still
# fail hard if the archive is missing or empty.
tar -czf hermes-backup-daily.tar.gz \
  --exclude='knowledge/我是老公/.git' \
  --exclude='knowledge/我是老公/.git/**' \
  --exclude='*/.git' \
  --exclude='*/.git/*' \
  $TAR_SRCS || echo "WARN: tar exit=$? (file changed as we read it)"

[ -s hermes-backup-daily.tar.gz ] || { echo "ERROR: tar produced no archive"; exit 1; }
# Stronger guard: a failed tar can leave a tiny stub that passes `-s`.
# Require real entries, e.g. the knowledge tree.
tar -tzf hermes-backup-daily.tar.gz | grep -q '^\.hermes/knowledge' \
  || { echo "ERROR: archive has no .hermes/knowledge entries"; exit 1; }

ARCHIVE_SIZE=$(du -h hermes-backup-daily.tar.gz | cut -f1)

# 2. 进入备份仓库
cd ~/hermes-backup

# 2b. 加大 http.postBuffer —— tar ~75MB 超过 git 默认 1MB buffer，
#     push 会中途断连 (unable to rewind rpc post data / curl 65)
git config --local http.postBuffer 524288000
git config --local http.lowSpeedLimit 1000
git config --local http.lowSpeedTime 300

# 3. 清理嵌入式 .git 目录（避免 embedded repo warnings）
find work/.hermes -name ".git" -type d 2>/dev/null | while read d; do
  rm -rf "$d"
done

# 4. 复制新tar到work目录
cp ~/hermes-backup-daily.tar.gz work/

# 5. Stage 增量
git add -A

# 有变化才提交
COMMITTED=0
if ! git diff --cached --quiet; then
  git commit -m "Backup $(date '+%Y-%m-%d %H:%M')"
  COMMITTED=1
fi

# Push
git push origin main

# 摘要写 stdout（cron 会原样投递给老公），细节留在日志里
SHA=$(git rev-parse --short HEAD)
if [ "$COMMITTED" -eq 1 ]; then
  summary "✅ Hermes备份完成 ${ARCHIVE_SIZE} → $SHA"
else
  summary "✅ Hermes备份无变化 ${ARCHIVE_SIZE} → $SHA"
fi

