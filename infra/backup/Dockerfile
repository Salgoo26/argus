# 운영 백업 (architecture 8-4) — pg_dump(서버와 같은 16) + age 암호화
#   docker compose run --rm backup once    지금 한 번
#   (기본 실행)                            매일 BACKUP_HOUR_UTC시에 한 번
FROM postgres:16-alpine

# age: 공개키로 암호화 — 서버에는 공개키만 두고, 복호화 개인키는 서버 밖에 보관한다
RUN apk add --no-cache age

COPY backup.sh /usr/local/bin/backup.sh
RUN chmod 0755 /usr/local/bin/backup.sh

# root로 실행: 첨부(argus-api)·원문(db-gateway) 볼륨은 각 앱 전용 계정 소유라 다른 계정으로는 읽을 수 없다.
# 볼륨은 읽기 전용으로만 붙인다 (docker-compose.prod.yml)
ENTRYPOINT ["/usr/local/bin/backup.sh"]
CMD ["schedule"]
