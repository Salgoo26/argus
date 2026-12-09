# 운영 배포 안내 (첫 배포 · 이후 배포)

설계는 [architecture 7·8절](../docs/architecture.md). 이 문서는 실행 순서만 다룬다.
서버는 상시 운영하지 않고 시연·점검할 때만 켠다(7-3). **모든 데이터는 가상**이다.

| 구성 | 값 |
|---|---|
| VM | AWS EC2 서울(ap-northeast-2), Ubuntu 24.04 LTS amd64, `t3.medium`(4GB), gp3 30GB, Elastic IP |
| 도메인 | `shop.<도메인>`(쇼핑몰·관리자) · `argus.<도메인>`(Argus) · `pay.<도메인>`(가상 PG 결제창) |
| 입구 | Caddy 80/443(HTTPS 자동 발급) + DB 게이트웨이 6432 |
| 배포 | `vX.Y.Z` 태그 푸시 → GitHub Actions(Deploy) → SSH → `scripts/deploy.sh` |

---

## 1. 계정·도메인 (사용자)

1. **AWS**: 가입 → 루트 계정 MFA → Billing의 **Budgets**에서 월 예산 경보(예: 20달러)
2. **Cloudflare**: 가입 → Registrar에서 도메인 구입 (WHOIS 가림 기본)

## 2. EC2 만들기 (AWS 콘솔, 사용자)

1. EC2 → 인스턴스 시작: Ubuntu Server 24.04 LTS(x86), `t3.medium`, 스토리지 gp3 30GB, 키 페어 새로 만들기(관리용 — 로컬에만 보관)
2. **보안 그룹**(인바운드)

   | 포트 | 출처 | 이유 |
   |---|---|---|
   | 22 | 0.0.0.0/0 | CD 러너 IP가 고정되지 않음 — 키 인증만 (8-6 개선 과제) |
   | 80, 443 | 0.0.0.0/0 | 웹 입구 (관리자 경로·Argus는 Caddy가 IP로 제한) |
   | 6432 | **관리자 IP/32만** | DB 게이트웨이 — Caddy를 거치지 않는 TCP 입구 (7-2) |

3. **Elastic IP** 할당 → 인스턴스에 연결 (정지했다 켜도 IP 유지)

## 3. DNS (Cloudflare, 사용자)

A 레코드 3개 → Elastic IP: `shop`, `argus`, `pay`. **Proxy status = DNS only(회색 구름)** — 프록시를 켜면 접속기록의 접속지가 Cloudflare IP가 되고 IP 제한이 무력화된다.

## 4. 이미지 공개 (GitHub, 사용자)

1. Actions → **Build & Publish** → Run workflow (main, 전체 빌드)
2. 프로필 → Packages → `argus/<앱>` 7개 각각: Package settings → Change visibility → **Public**

## 5. VM 준비 (SSH로 접속해서, Git Bash에서)

```bash
ssh -i <관리용 키.pem> ubuntu@<Elastic IP>
```

VM 안에서:

```bash
# Docker (공식 apt 저장소)
sudo apt-get update && sudo apt-get install -y ca-certificates curl git
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
sudo apt-get update && sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin

# 배포 전용 계정 (docker 그룹 = 사실상 root 권한 — 8-6 "호스트 관리자 경로")
sudo adduser --disabled-password --gecos "" deploy
sudo usermod -aG docker deploy
sudo install -d -o deploy -g deploy /srv/argus /srv/argus-backups

# 레포 (공개 — 인증 불필요)
sudo -u deploy git clone https://github.com/Salgoo26/argus.git /srv/argus
```

**CD용 SSH 키** — 로컬 Git Bash에서 만들고 공개키만 VM에 넣는다:

```bash
ssh-keygen -t ed25519 -N "" -C argus-cd -f ~/.ssh/argus_cd
cat ~/.ssh/argus_cd.pub        # 이 한 줄을 VM의 /home/deploy/.ssh/authorized_keys 에
```

```bash
# VM 안에서
sudo install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
echo "<위 공개키 한 줄>" | sudo tee /home/deploy/.ssh/authorized_keys >/dev/null
sudo chown deploy:deploy /home/deploy/.ssh/authorized_keys && sudo chmod 600 /home/deploy/.ssh/authorized_keys
```

**백업 암호화 키** — 로컬에서 만들고 **개인키는 서버에 올리지 않는다**:

```bash
docker run --rm alpine:3.23 sh -c "apk add -q age >/dev/null && age-keygen" > argus-backup-key.txt
grep -o 'age1[0-9a-z]*' argus-backup-key.txt   # 공개키 → .env의 BACKUP_AGE_RECIPIENT
```

`argus-backup-key.txt`는 비밀번호 관리자 등 서버 밖에 보관한다(복원 때만 필요).

## 6. VM의 .env (VM 안에서, deploy 계정)

```bash
sudo -iu deploy
cd /srv/argus
bash scripts/init-env.sh          # .env.example 복사 + 시크릿을 VM에서 새 무작위 값으로
chmod 600 .env
nano .env
```

- 맨 아래 **운영(VM) 전용** 블록의 주석을 풀어 채운다: `COMPOSE_FILE`(운영 두 파일), `DOMAIN`, `ACME_EMAIL`, `ADMIN_ALLOW_IPS`, `DB_GATEWAY_PORT=6432`, `BACKUP_AGE_RECIPIENT`
- 파일 위쪽의 `COMPOSE_FILE=` 로컬 값 줄은 지운다(아래 운영 값 하나만)
- `IMAGE_TAG`는 비워 둔다 — 배포 스크립트가 넣는다
- 웹 푸시 키(선택)는 첫 배포 뒤에 만든다(8절 끝)

값 확인은 가려서만: `sed -E 's/=.+/=<set>/' .env`

## 7. GitHub Actions 시크릿 (Settings → Secrets and variables → Actions, 사용자)

| 이름 | 값 |
|---|---|
| `VM_HOST` | Elastic IP |
| `VM_USER` | `deploy` |
| `VM_SSH_KEY` | `~/.ssh/argus_cd` 파일 내용 전체(개인키) |
| `VM_KNOWN_HOSTS` | 로컬에서 `ssh-keyscan -t ed25519 <Elastic IP>` 결과 한 줄 |

## 8. 첫 배포

main의 최신 커밋에 버전 태그를 붙여 푸시한다(Git Bash, 레포 루트):

```bash
git switch main && git pull
git tag v0.1.0
git push origin v0.1.0
```

Actions → **Deploy**가 이미지 태그 → VM 배포 → 헬스체크까지 진행한다. 첫 기동에서 Caddy가 인증서를 발급받는다(DNS가 VM을 가리켜야 함).

배포 뒤 계정 준비(VM 안에서, deploy 계정, `/srv/argus`):

```bash
docker compose exec argus-api python -m app.scripts.users create-officer officer --reason "최초 담당자"
docker compose exec argus-api python -m app.scripts.users set-password ops_park
```

플랫폼 관리자(ops_park 등)의 비밀번호는 `.env`의 `PLATFORM_SEED_OPERATOR_PASSWORD`다.

웹 푸시(선택, HTTPS가 있어야 동작): 키를 만들어 `.env`의 `ARGUS_VAPID_PUBLIC_KEY`·`ARGUS_VAPID_PRIVATE_KEY`에 넣고 `ARGUS_VAPID_SUBJECT=mailto:<연락처>` → `docker compose up -d argus-api argus-worker`

```bash
docker compose run --rm --no-deps argus-api python -m app.scripts.vapid_keys
```

## 9. 이후 배포 · 롤백 · 끄기

- **배포**: PR 머지 → main 빌드 & 게시 완료 확인 → `git tag vX.Y.Z && git push origin vX.Y.Z`
- **롤백**: 헬스체크 실패 시 스크립트가 직전 버전으로 자동으로 되돌린다(앱만). 수동으로는 이전 태그를 다시 푸시할 수 없으니 VM에서 `bash scripts/deploy.sh <이전 태그>`
- **DB 복구**(수동): `/srv/argus-backups/<시각>/` → 개인키로 `age -d -i argus-backup-key.txt platform-db.dump.age | pg_restore ...`
- **끄기**: EC2 콘솔에서 인스턴스 **중지** — 디스크·Elastic IP 요금만 남는다. 다시 켜면 컨테이너는 `restart: unless-stopped`로 함께 올라온다
- **백업 지금 한 번**: `docker compose run --rm backup once`
