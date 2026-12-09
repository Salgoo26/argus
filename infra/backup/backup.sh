#!/bin/sh
# 운영 백업 (architecture 8-4)
# - platform DB, argus DB: pg_dump(-Fc) 각각
# - 볼륨: argus-attachments(첨부 — DB의 SHA-256과 함께 복구돼야 무결성 검사 통과),
#         gateway-data(2티어 원문 — 원장의 원문 참조·지문과 대조)
# - 전부 age 공개키로 암호화(백업에도 가상 개인정보·접속기록이 있다), 7일 보관 뒤 삭제
#   (파기된 데이터가 백업에 남는 기간을 보관 주기로 한정)
# 사용: backup.sh once | schedule
# 알려진 한계: gateway-data의 SQLite는 실행 중에 파일째 묶는다 — 쓰기와 겹치면 마지막 몇 건이 어긋날 수 있다
set -eu
set -o pipefail
umask 077

: "${BACKUP_AGE_RECIPIENT:?BACKUP_AGE_RECIPIENT가 필요하다 (age 공개키)}"
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
HOUR_UTC="${BACKUP_HOUR_UTC:-18}"   # 18시 UTC = 03시 KST
DEST=/backups

log() { echo "[backup] $(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

encrypt() { age -r "$BACKUP_AGE_RECIPIENT" -o "$1"; }

run_once() {
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  tmp="$DEST/.tmp-$ts"
  mkdir -p "$tmp"

  log "platform DB 덤프"
  PGPASSWORD="$PLATFORM_DB_PASSWORD" pg_dump -h "$PLATFORM_DB_HOST" -U "$PLATFORM_DB_USER" \
    -d "$PLATFORM_DB_NAME" -Fc | encrypt "$tmp/platform-db.dump.age"

  log "argus DB 덤프"
  PGPASSWORD="$ARGUS_DB_PASSWORD" pg_dump -h "$ARGUS_DB_HOST" -U "$ARGUS_DB_USER" \
    -d "$ARGUS_DB_NAME" -Fc | encrypt "$tmp/argus-db.dump.age"

  log "볼륨 묶기 (attachments, gateway-data)"
  tar -C /src -cf - attachments gateway-data | encrypt "$tmp/volumes.tar.age"

  (cd "$tmp" && sha256sum ./*.age > SHA256SUMS)
  # 다 만들어진 뒤에만 이름을 붙인다 — 중간에 실패한 백업이 정상 백업처럼 보이지 않게
  mv "$tmp" "$DEST/$ts"
  log "완료: $DEST/$ts"

  # 보관 기간이 지난 백업 삭제 (이름이 20…으로 시작하는 완성본만)
  find "$DEST" -mindepth 1 -maxdepth 1 -type d -name '20*' -mmin +$((RETENTION_DAYS * 1440)) \
    -print -exec rm -rf {} +
}

case "${1:-schedule}" in
  once)
    trap 'rm -rf "$DEST"/.tmp-*' EXIT
    run_once
    ;;
  schedule)
    log "매일 ${HOUR_UTC}:00 UTC에 백업, 보관 ${RETENTION_DAYS}일"
    while true; do
      now=$(date -u +%s)
      wait=$(( (HOUR_UTC * 3600 - now % 86400 + 86400) % 86400 ))
      [ "$wait" -eq 0 ] && wait=86400
      sleep "$wait"
      # 실패해도 다음 날 다시 시도한다 — 실패 흔적(.tmp-*)은 지우고 로그만 남긴다
      if ! (run_once); then
        rm -rf "$DEST"/.tmp-*
        log "실패 — 로그 확인 필요"
      fi
    done
    ;;
  *)
    echo "사용: backup.sh once | schedule" >&2
    exit 2
    ;;
esac
