#!/usr/bin/env bash
# 운영 배포 (architecture 8-1 ③) — VM에서 실행한다. 보통은 CD 워크플로(deploy.yml)가 SSH로 부른다:
#
#   cd /srv/argus && git fetch --force --tags origin \
#     && git show v1.2.0:scripts/deploy.sh > /tmp/argus-deploy.sh && bash /tmp/argus-deploy.sh v1.2.0
#
# (배포할 버전의 스크립트를 꺼내 실행한다 — 지금 체크아웃된 옛 버전의 스크립트가 아니라)
#
# 순서: 코드(compose·Caddyfile) 체크아웃 → 이미지 받기 → DB 백업 → 마이그레이션(일회성 컨테이너) → 기동
#       → 헬스체크 → 실패하면 직전 버전으로 롤백 (앱만. DB는 백업에서 수동 복구 — 8-2)
#
# 전제: 레포가 VM의 이 위치에 clone돼 있고, 레포 루트의 .env에
#       COMPOSE_FILE=infra/docker-compose.yml:infra/docker-compose.prod.yml 과 운영 값이 채워져 있다
set -Eeuo pipefail   # -E: 함수 안의 실패도 ERR 트랩(롤백)으로

NEW_TAG="${1:?사용: deploy.sh <버전 태그, 예: v1.2.0>}"
if [[ ! "$NEW_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "버전 태그 형식이 아닙니다: $NEW_TAG (vX.Y.Z)" >&2
  exit 2
fi

APP_DIR="${ARGUS_APP_DIR:-/srv/argus}"
cd "$APP_DIR"
[[ -f .env ]] || { echo ".env가 없습니다: $APP_DIR/.env" >&2; exit 2; }

# 오래 떠 있어야 하는 서비스 — 일회성(migrate·seed)과 백업 실행분은 빼고
LONG_RUNNING=(caddy platform-db platform-api platform-relay platform-web db-gateway
              mock-pg-db mock-pg mock-courier-db mock-courier
              argus-db argus-api argus-worker argus-web backup)
HEALTH_TIMEOUT_SEC="${DEPLOY_HEALTH_TIMEOUT_SEC:-300}"

log() { echo "[deploy] $(date -u +%H:%M:%SZ) $*"; }

set_image_tag() {
  if grep -q '^IMAGE_TAG=' .env; then
    sed -i "s/^IMAGE_TAG=.*/IMAGE_TAG=$1/" .env
  else
    echo "IMAGE_TAG=$1" >> .env
  fi
}

# 헬스체크가 있는 컨테이너는 healthy, 없는 것(relay·worker·backup 등)은 running이어야 통과
wait_healthy() {
  local deadline=$(( $(date +%s) + HEALTH_TIMEOUT_SEC ))
  while (( $(date +%s) < deadline )); do
    local ok=1 svc cid state health
    for svc in "${LONG_RUNNING[@]}"; do
      cid=$(docker compose ps -q "$svc" 2>/dev/null || true)
      if [[ -z "$cid" ]]; then ok=0; break; fi
      state=$(docker inspect -f '{{.State.Status}}' "$cid")
      health=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$cid")
      if [[ "$state" != "running" ]] || [[ -n "$health" && "$health" != "healthy" ]]; then
        ok=0; break
      fi
    done
    if (( ok )); then return 0; fi
    sleep 5
  done
  log "헬스체크 시간 초과 — 상태:"
  docker compose ps -a >&2 || true
  return 1
}

PREV_REF=$(git rev-parse HEAD)
PREV_TAG=$(grep -E '^IMAGE_TAG=' .env | cut -d= -f2- || true)
DEPLOYING=0

rollback() {
  local status=$?
  (( DEPLOYING )) || exit "$status"
  trap - ERR
  log "배포 실패 (exit $status)"
  if [[ -z "$PREV_TAG" || "$PREV_TAG" == "$NEW_TAG" ]]; then
    log "되돌릴 직전 버전이 없습니다 — 그대로 둡니다"
    exit 1
  fi
  log "직전 버전 $PREV_TAG 으로 롤백 (앱만 — DB는 배포 전 백업에서 수동 복구)"
  # 롤백 단계의 실패도 여기서 받아 안내한다 (set -e로 말없이 끝나지 않게)
  set +e
  if git checkout --quiet --detach "$PREV_REF" \
    && set_image_tag "$PREV_TAG" \
    && docker compose up -d --remove-orphans \
    && wait_healthy; then
    log "롤백 완료: $PREV_TAG"
  else
    log "롤백도 실패 — 수동 조치 필요 (git checkout $PREV_REF, .env IMAGE_TAG=$PREV_TAG, docker compose up -d)"
  fi
  exit 1
}
trap rollback ERR

log "배포 시작: ${PREV_TAG:-(첫 배포)} → $NEW_TAG"
DEPLOYING=1

# 1) 이 버전의 compose·Caddyfile
git checkout --quiet --detach "$NEW_TAG"
set_image_tag "$NEW_TAG"

# 2) 이미지 — GHCR(공개 패키지)에서 받고, 백업 이미지만 VM에서 빌드
log "이미지 받기"
docker compose pull --quiet --ignore-buildable
docker compose build --quiet backup

# 3) DB 백업 — 마이그레이션 전에 (8-1 ③). 첫 배포에서도 DB를 먼저 띄워 빈 상태를 남긴다
log "DB 기동·백업"
docker compose up -d --wait platform-db argus-db
docker compose run --rm backup once

# 4) 마이그레이션 — 일회성 컨테이너. 실패하면 여기서 멈추고 롤백
log "마이그레이션"
docker compose run --rm platform-migrate
docker compose run --rm argus-migrate

# 5) 기동 (시드는 비어 있을 때만 넣는다)
log "기동"
docker compose up -d --remove-orphans

# 6) 헬스체크 (/healthz 등 이미지의 HEALTHCHECK)
log "헬스체크 (최대 ${HEALTH_TIMEOUT_SEC}초)"
wait_healthy

DEPLOYING=0
trap - ERR
docker image prune -f >/dev/null || true
log "배포 완료: $NEW_TAG"
