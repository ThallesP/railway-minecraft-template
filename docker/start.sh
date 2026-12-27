#!/usr/bin/env bash
set -euo pipefail

export CREATE_CONSOLE_IN_PIPE="${CREATE_CONSOLE_IN_PIPE:-true}"

# Fit the Java heap inside the service's memory limit. Railway's Free and Trial
# plans cap a service at 0.5 GB and 1 GB, which is less than the default heap, so
# the JVM gets killed mid-start (often leaving a half-written world behind).
to_mb() {
  local v="${1^^}"
  case "$v" in
    *G) echo $(( ${v%G} * 1024 )) ;;
    *M) echo "${v%M}" ;;
    *K) echo $(( ${v%K} / 1024 )) ;;
    ''|*[!0-9]*) echo "" ;;
    *) echo $(( v / 1048576 )) ;;
  esac
}

limit_bytes=""
if [ -r /sys/fs/cgroup/memory.max ]; then
  limit_bytes="$(cat /sys/fs/cgroup/memory.max)"
elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then
  limit_bytes="$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes)"
fi

if [[ "${limit_bytes}" =~ ^[0-9]+$ ]] && [ "${limit_bytes}" -lt 1099511627776 ]; then
  limit_mb=$(( limit_bytes / 1048576 ))
  # JVM metaspace, threads and the dashboard need roughly 500 MB next to the heap.
  room_mb=$(( limit_mb - 500 ))
  wanted_mb="$(to_mb "${MAX_MEMORY:-${MEMORY:-1G}}")"
  echo "[template] Memory limit ${limit_mb} MB, heap requested ${wanted_mb:-?} MB"
  if [ "${room_mb}" -lt 384 ]; then
    echo "[template] This service only has ${limit_mb} MB of memory. A Minecraft server needs at least 1 GB."
    echo "[template] Railway's Free plan caps services at 0.5 GB: upgrade to Hobby (or Trial, 1 GB) and redeploy."
    exit 1
  fi
  if [ -n "${wanted_mb}" ] && [ "${wanted_mb}" -gt "${room_mb}" ]; then
    echo "[template] Lowering the heap to ${room_mb} MB so it fits; upgrade your plan for a bigger server."
    export MAX_MEMORY="${room_mb}M"
    export INIT_MEMORY="${room_mb}M"
  fi
fi

app_entry="${APP_ENTRY:-/app/server}"
run_uid="${UID:-1000}"
run_gid="${GID:-1000}"

/start &
mc_pid=$!

if command -v gosu >/dev/null 2>&1; then
  gosu "${run_uid}:${run_gid}" "${app_entry}" &
else
  "${app_entry}" &
fi
app_pid=$!

shutdown() {
  kill -TERM "${mc_pid}" "${app_pid}" 2>/dev/null || true
  wait "${mc_pid}" "${app_pid}" 2>/dev/null || true
}

trap shutdown SIGTERM SIGINT

wait -n "${mc_pid}" "${app_pid}"
exit_code=$?
shutdown
exit "${exit_code}"
