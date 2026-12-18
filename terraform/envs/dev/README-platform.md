# 플랫폼: 네트워크, GKE, 배스천, Cloud SQL

> **12/18 상태:** 이 문서의 리소스는 12/18 GCP 프로젝트 삭제로 모두 사라졌습니다. 다시 만드는 순서는 `docs/restore-runbook.md`를 봅니다.

`apis-platform.tf`, `network.tf`, `gke.tf`, `gke-nodepools.tf`, `bastion.tf`, `bastion-rbac.tf`, `cloudsql.tf`와 `*-platform.tf`가 만드는 것입니다. 기본 리소스(버킷, 이미지 창고 등)는 `README.md`(PR #8)를 보세요.

## 만들어지는 것 (`plan`에서 확인)
이 문서의 처음 구성(PR #12)은 `15 + 3 × (bastion_users에 적은 사람 수)`개였습니다. 비공개 Standard 재구성(이슈 #21)으로 노드 풀, 노드 서비스 계정과 권한, Docker Hub 복사본 저장소가 추가되었고 GKE 클러스터는 새로 생성됩니다(옛 Autopilot 클러스터는 11/6에 삭제해 상태 파일에도 없으므로 `plan`에서 교체가 아니라 추가로 나타납니다). 정확한 개수는 `plan`에서 확인합니다.

| 파일 | 리소스 | 쉬운 설명 |
|---|---|---|
| `apis-platform.tf` | API 5개 | compute, container, iap, oslogin, sqladmin |
| `network.tf` | VPC, 서브넷, 방화벽 1개 | 우리 전용 네트워크. SSH는 IAP 대역에서만 허용 |
| `nat.tf` | Cloud Router, Cloud NAT | 비공개 노드·파드가 인터넷으로 나가는 연결만 허용(들어오는 연결은 열리지 않음) |
| `bastion.tf` | 서비스 계정, VM(임시 외부 IP), 권한들 | 팀원이 GKE에 들어가는 통로(작은 VM 1대) |
| `bastion-rbac.tf` | 사용자 지정 역할 1개, 베스천 서비스 계정에 연결 | 베스천이 Helm 차트가 만드는 쿠버네티스 권한 규칙(Role, RoleBinding)을 만들 수 있게 함 (이슈 #43) |
| `gke.tf` | GKE Standard 클러스터 1개(비공개, 한 구역) | Valkey, MLflow, 추론 서버(필요하면 Airflow)가 올라갈 곳. 관리 주소에 공개 IP가 없고 배스천에서만 접속 |
| `gke-nodepools.tf` | 노드 풀 2개(`fixed`, `worker`), 노드용 서비스 계정과 권한 | `fixed`는 항상 떠 있어야 하는 것, `worker`는 작업용(일반 VM `e2-highmem-2`, 일이 없으면 0개. 매일 학습과 매시 배치 작업이 씀(이슈 #115). 학습은 중간에 회수되면 안 되는 단계가 있어 12/2 Spot에서 일반으로 바꿈(이슈 #96), 학습 파드 메모리 부족으로 12/12 메모리형으로 바꿈(이슈 #127)) |
| `registry.tf` | (추가) `dockerhub-mirror` 저장소 | 비공개 노드가 인터넷 없이 Docker Hub 이미지를 받는 복사본 |
| `cloudsql.tf` | Cloud SQL 인스턴스 + DB `newsdb` | 뉴스 DB. g1-small(공유 코어), 삭제 방지, 매일 백업 |
| `cloudsql-databases.tf` | DB `behavior_logs`, `airflow`, `mlflow` | 같은 인스턴스 안에서 서비스별 DB 분리(멘토 11/5). 계정은 Terraform 밖에서 생성. 모든 DB(`newsdb` 포함)는 `deletion_policy = "ABANDON"`이라 코드에서 지워도 실제 DB는 남음 |
| `cloudsql-proxy.tf` | 서비스 계정 `cloudsql-proxy`, `roles/cloudsql.client`, Workload Identity 연결 | Auth Proxy용. 파드 매니페스트는 `k8s/cloud-sql-proxy/` |
| `logging-server-db.tf` | `logging-server`의 `roles/cloudsql.client`, Secret 껍데기 3개(`logging-api-database-url`, `logging-api-db-password`, `logging-airflow-db-password`)와 접속 Secret 읽기 권한 | 로깅 서버(Cloud Run)가 Cloud SQL 소켓으로 접속. Secret 값(버전)은 Terraform 밖에서 넣음 |

## 설계 결정
- **GKE는 비공개 Standard 클러스터**입니다(멘토 11/5, 이슈 #21). 노드와 관리 주소 모두 공개 IP가 없고, 관리 주소에는 VPC 서브넷(배스천이 있는 곳) 안에서만 접속됩니다. 내 컴퓨터에서 직접 `kubectl`은 되지 않으며 **배스천을 거쳐야** 합니다.
- **한 구역(zonal)** 입니다(`asia-northeast3-a`). 구역은 클러스터를 만든 뒤 바꿀 수 없습니다. **Dataplane V2**(NetworkPolicy가 동작하는 네트워크 방식)도 만들 때만 고를 수 있다고 알고 있습니다(**[확인 필요]**).
- **이미지는 Artifact Registry 복사본**에서 받는 것을 기본으로 합니다. NAT가 생긴 뒤에도 Docker Hub가 아닌 곳(`registry.k8s.io`, `quay.io` 등)의 이미지는 `news-rec` 저장소에 복사해 쓰는 것을 원칙으로 합니다. 필수 조건은 아니고, 원본 태그가 바뀌거나 지워져도 같은 이미지를 쓰고 NAT가 끊겨도 이미지를 받기 위한 선택 정책입니다(**[계획]** 예: `git-sync` 복사본은 PR #39 머지 후 반영). Helm 차트를 설치하기 전에 `helm template`로 이미지 목록을 확인합니다.
- **Cloud NAT는 나가는 연결만 허용**합니다(이슈 #36). 11/16 시험에서 NAT 없이는 GitHub, OpenRouter, registry.k8s.io에 8초 안에 닿지 않는 것을 확인했습니다. 밖에서 안으로 들어오는 연결은 열리지 않으며 접속은 계속 배스천뿐입니다. Airflow git sync와 OpenRouter 호출에 필요합니다.
- **파드는 Workload Identity로 GCP에 접속**합니다(키 파일 없음). 파드별 서비스 계정 연결은 서비스를 올릴 때 추가합니다.
- **배스천**은 임시 외부 IP를 가지지만 SSH 방화벽은 IAP 대역(35.235.240.0/20)에서만 열립니다. 로그인은 구글 계정(OS Login)이고 키 파일은 없습니다. 외부 IP는 `apt` 등 인터넷을 쓰기 위한 것이며(파드와 노드의 외부 접속은 Cloud NAT) GKE 접속 허용과는 무관합니다.
- **베스천의 RBAC 권한**(이슈 #43): Helm 차트(예: Airflow)가 쿠버네티스 안에 Role/RoleBinding을 만들려면 설치 계정에 `container.roles.*`, `container.roleBindings.*`와 함께 `container.roles.escalate`, `container.roles.bind`가 필요합니다. 쿠버네티스는 자신이 가진 RBAC 권한만 새 Role에 담게 하는데, GCP IAM(`container.developer`)으로 받은 권한은 이 검사에 포함되지 않기 때문입니다(11/17 `helm upgrade`에서 `attempting to grant RBAC permissions not currently held`로 확인). 클러스터 전체 권한(`container.clusterRoles.*`)은 주지 않아 `container.admin`보다 좁지만, **프로젝트 IAM은 네임스페이스를 구분하지 못해서** escalate·bind가 `kube-system`을 포함한 **모든 네임스페이스**에 적용됩니다. 그래서 이론상 베스천 계정이 강한 Role을 만들어 자기에게 연결하면 클러스터 전체 권한으로 넓어질 수 있습니다. **배스천 사용자 모두가 이 위험을 가집니다**: `bastion.tf`의 `bastion_user`(`roles/iam.serviceAccountUser`)로 `bastion_users`에 적은 사람은 모두 배스천 서비스 계정을 쓰고, 11/26 #77로 사용자가 추가되어 지금은 2명 이상입니다. 방어선은 ① IAP·OS Login(구글 계정 인증, 팀원만 등록) ② `bastion_users`를 팀원으로만 유지하는 것입니다. 한계: 배스천에서 친 `kubectl`은 클러스터 감사 로그에 사람이 아니라 배스천 서비스 계정으로 남아, 누가 했는지는 개인 터미널 기록에만 남습니다. **회수 조건**(#95): 배스천 서비스 계정에 IAM 대신 쿠버네티스 RoleBinding으로 `airflow` 네임스페이스 권한만 주고, 그 상태에서 Airflow `helm upgrade`(`rbac.create: true`)가 escalate·bind 없이 성공하면 `bastion-rbac.tf`에서 두 권한을 뺍니다. 그 전에는 Helm이 Role을 다시 만들 때(차트 버전 변경, RBAC 설정 변경) 필요해서 유지합니다.
- **Cloud SQL**은 허용 네트워크를 하나도 열지 않아 직접 접속이 안 되고, Auth Proxy(구글 계정 인증, 암호화)로만 접속합니다. 비공개 IP로 바꾸는 것은 후속 결정입니다.
- **DB 비밀번호는 Terraform으로 만들지 않습니다.** 상태 파일에 평문으로 남기 때문입니다(아래 "DB 사용자 만들기").

## 변수 파일에 추가할 것 (terraform.tfvars, 커밋하지 않음)
```
bastion_users = ["user:<접속할-구글-계정>"]
```
GKE 관리 주소는 비공개라서 내 공인 IP를 허용 목록에 넣지 않습니다(이전 `extra_authorized_cidrs` 변수는 없어졌습니다).

## 실행 순서
```bash
terraform init -backend-config="bucket=<프로젝트-ID>-tfstate"
terraform fmt -check
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```
- GKE 클러스터 생성은 시간이 걸립니다(보통 10분 안팎, 제 추정). Cloud SQL도 몇 분 걸립니다.
- 배스천 VM 시작 스크립트가 `kubectl`과 GKE 인증 도구를 설치합니다. 실패하면 VM에 접속해 `sudo apt-get install -y kubectl google-cloud-cli-gke-gcloud-auth-plugin`을 실행합니다.
- 배스천의 부팅 이미지는 Debian 13입니다. Debian 12 이미지(커널 6.1.0-55, 2026-11-14 빌드)에서 VM이 반복해서 멈춰 바꿨습니다(이슈 #46). 이미지를 바꾸면 VM이 교체되고, **VM이 교체되면 접속 권한(OS Login, IAP)이 사라집니다**(VM에 붙은 IAM 정책이라 VM과 함께 지워지며 11/17에 두 번 확인했습니다). 교체 뒤에는 아래 명령으로 다시 만듭니다: `terraform apply -target=google_compute_instance_iam_member.bastion_os_login -target=google_iap_tunnel_instance_iam_member.bastion_iap`. VM이 교체될 때 이 두 바인딩도 같이 다시 만들어지게 하는 근본 해결(`replace_triggered_by`)은 후속으로 합니다. 현재 VM의 이미지는 `debian-13-trixie-v20261116`입니다(2026-11-19 `gcloud compute disks describe`로 확인). 같은 멈춤이 재발하면 `image`를 이 이름으로 고정합니다. 패밀리(`debian-13`)를 유지하는 것은 새 VM이 보안 패치가 된 최신 빌드를 받게 하기 위해서이고, 고정하면 패치가 늦어집니다.

## Airflow 로그 저장소 (이슈 #50)
`airflow-logs.tf`가 만듭니다. Airflow 로그를 디스크 대신 GCS에 저장해, 로그가 폭증해도 디스크가 가득 차 서버가 멈추지 않게 합니다(멘토 11/16).
- 버킷 `<프로젝트-ID>-airflow-logs`: 생성 60일이 지난 객체를 자동 삭제하는 **수명주기 규칙**(`age = 60`, `Delete`)이 있습니다. GCS의 "보존 정책(retention policy)"은 삭제를 **막는** 기능이라 쓰지 않습니다.
- 권한: GCP 서비스 계정 `airflow`에 이 버킷의 객체 읽기·쓰기(`roles/storage.objectUser`, 이 버킷에만). 작업 로그는 스케줄러·트리거러가 올리고, 화면은 API 서버가 읽으므로 `airflow-api-server`도 Workload Identity로 연결했습니다.
- Airflow 쪽 설정: `config.logging.remote_logging=True`, `config.logging.remote_base_log_folder=gs://<프로젝트-ID>-airflow-logs/logs`, `apiServer`의 서비스 계정 주석 `iam.gke.io/gcp-service-account`. 설치 값은 `helm/airflow`(이슈 #35)에서 관리합니다.
- 로그 디스크(5Gi)는 작업 중 임시 파일용으로 남겨 둡니다.

## 클러스터에 접속하기
클러스터는 비공개라서 **배스천에서만** 접속합니다.
```bash
terraform output bastion_ssh_command
```
출력된 명령을 실행해 VM에 들어간 뒤(배스천은 꺼져 있을 수 있으니 먼저 `gcloud compute instances start news-rec-bastion --zone asia-northeast3-a`) 아래를 실행합니다.
```bash
gcloud container clusters get-credentials news-rec-gke --zone asia-northeast3-a --internal-ip --project <프로젝트-ID>
kubectl get namespaces
```
- `--internal-ip`는 비공개 관리 주소(내부 주소)로 접속하라는 뜻입니다.
- 노드가 0개이면 `kubectl get nodes`는 비어 있는 것이 정상입니다. 접속이 되는지는 `kubectl get namespaces`로 확인합니다.

## Airflow 서비스 계정 (이슈 #37)
`airflow-sa.tf`가 만듭니다. Airflow 작업이 키 파일 없이 GCS에 접근하는 신분입니다.
- GCP 서비스 계정 `airflow`를 Workload Identity로 쿠버네티스 서비스 계정 `airflow-scheduler`, `airflow-triggerer`, `airflow-task`(`airflow` 네임스페이스. `airflow-task`는 KubernetesPodOperator 작업 파드 전용이고 차트가 만들지 않아 `kubectl`로 따로 만듭니다)와 연결합니다. 파드가 이 계정을 쓰려면 Helm 값에서 각 서비스 계정에 `iam.gke.io/gcp-service-account: airflow@<프로젝트-ID>.iam.gserviceaccount.com` 주석을 붙여야 합니다(이 PR에는 포함되지 않음).
- 권한은 `<프로젝트-ID>-raw-logs` 버킷의 `served/`, `actions/`, `manifests/` 경로에 한해 `storage.objects.create`, `get`, `delete`만 줍니다(목록 조회 없음). 덮어쓰기에는 create와 delete가 함께 필요한데 둘 다 있으므로 허용된 경로에서는 덮어쓸 수 있습니다. 원본 덮어쓰기를 막으려면 DAG 업로드에 `if_generation_match=0` 조건을 거세요(이미 있으면 412 오류). 사용자 지정 역할과 조건부 권한으로 구현했습니다.
- 태스크 환경 값: `GOOGLE_CLOUD_PROJECT=<프로젝트-ID>`, `GCS_BUCKET=<프로젝트-ID>-raw-logs`, `GCS_PREFIX`는 쓰지 않습니다.

## DB 사용자 만들기 (비밀번호는 코드에 쓰지 않음)
```bash
PW="$(openssl rand -base64 24 | tr -d '/+=\n')"; printf '%s' "$PW" | gcloud secrets versions add logging-api-db-password --data-file=- && gcloud sql users create logging_api --instance=news-rec-pg --password="$PW"; unset PW
```
gcloud 592.0.0에는 `--prompt-for-password` 옵션이 없고 `--password`만 있습니다. 위 명령은 비밀번호를 화면에 출력하지 않고 Secret Manager에 먼저 저장한 뒤 같은 값으로 계정을 만듭니다. 비밀번호는 채팅과 레포에 올리지 않습니다.
- Secret 껍데기는 Terraform(`logging-server-db.tf`)이 만들므로, 처음부터 다시 만들 때는 `terraform apply` 다음에 위 명령으로 **값만** 넣습니다. 11/17~18에 gcloud로 먼저 만든 3개는 11/30에 `terraform import`로 가져왔습니다.
- 계정: `logging_api`, `logging_airflow`(시크릿 `logging-api-db-password`, `logging-airflow-db-password`). 권한(GRANT)은 서비스 담당자가 검증한 SQL로 부여합니다.
- 접속: 클러스터 안에서 `cloud-sql-proxy.airflow.svc:5432`(Auth Proxy, `k8s/cloud-sql-proxy/`). NetworkPolicy로 `airflow` 네임스페이스에서만 들어올 수 있습니다.
- `max_connections`는 g1-small에서 50입니다(2026-11-17 실측). 서비스별 연결 풀 크기를 합쳐 이 값을 넘지 않게 합니다.

## GitHub Actions 인증과 프런트 배포 계정 (이슈 #40)
`github-wif.tf`가 만듭니다. GitHub Actions가 **키 파일 없이** GCP에 인증하게 합니다(Workload Identity Federation).
- WIF 풀 `github`와 GitHub 공급자 `github`: 조직 `asac-news-rec`의 실행만 받습니다(`attribute_condition`).
- 배포 서비스 계정 `frontend-deploy`: `asac-news-rec/frontend`의 `frontend-production` 환경 실행만 이 계정을 대신 쓸 수 있습니다(`repo:asac-news-rec@349611381/frontend@1437850587:environment:frontend-production`). 브랜치(`main`) 제한은 GitHub 환경 설정(deployment branches)으로 합니다.
- 권한: `news-rec` 이미지 저장소 업로드(`artifactregistry.writer`), Cloud Run `news-feed` 서비스 갱신(`run.developer`, 그 서비스에만), 런타임 계정 `news-feed-run`을 쓸 권한(`serviceAccountUser`, 그 계정에만).
- 워크플로에서 쓰는 값: 공급자 `projects/<프로젝트-번호>/locations/global/workloadIdentityPools/github/providers/github`, 서비스 계정 `frontend-deploy@<프로젝트-ID>.iam.gserviceaccount.com`. 워크플로 권한에 `id-token: write`가 필요합니다.
- **남은 것**: 백엔드 배포(`github-actions` 계정)는 아직 서비스 계정 키 파일(2026-11-10 생성)을 씁니다. WIF로 옮기고 키를 삭제하는 것은 후속 이슈로 합니다.

## 백엔드 개발용 기한부 DB 계정 (`backend-dev-access.tf`, `sql/newsdb/V13__backend_dev_role.sql`)
관리자(postgres) 비밀번호를 나누어 주지 않고, 후보선정 표만 고칠 수 있는 계정을 기한부로 줍니다(12/11 태원 님 요청).
- DB: 로그인 계정 `news_backend_dev`(**2026-12-18 23:59 KST 만료**, 동시 접속 3개)는 접속하면 소유 그룹 `news_candidate_owner`로 동작합니다. 그룹은 V11의 새 표 5개와 새로 만드는 표의 주인이고, 기존 표 5개는 읽기만 합니다.
- GCP: `backend_dev_users`(terraform.tfvars)에 적은 사람에게 비밀번호 Secret(`news-db-backend-dev-password`) 읽기만 줍니다. IAM 조건으로 `backend_dev_access_expires`(기본 2026-12-19 00:00 KST)에 자동 만료됩니다. Cloud SQL 연결 자격(`roles/cloudsql.client`)은 주지 않습니다.
- 접속 길은 배스천 하나입니다(`bastion_users`에 있어야 함). 배스천에는 psql이 없으므로, 내 PC → 배스천 SSH 터널 → 클러스터의 `cloud-sql-proxy`로 이어 내 PC의 psql로 접속합니다.
  1. 내 PC 터미널 A: `gcloud compute ssh news-rec-bastion --zone asia-northeast3-a --tunnel-through-iap --project final-project-513508 -- -L 5433:127.0.0.1:5433`
  2. 1번으로 열린 배스천 셸: `kubectl -n airflow port-forward svc/cloud-sql-proxy 5433:5432`
  3. 내 PC 터미널 B: `PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-backend-dev-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=news_backend_dev"`
  - port-forward는 파드로 직접 들어가므로 `airflow` 네임스페이스만 허용하는 NetworkPolicy와 관계없이 닿습니다 **[확인 필요: 첫 접속에서 확인]**. 클러스터가 켜져 있어야 합니다.
- 적용 순서: `terraform apply`(Secret 껍데기·권한) → 비밀번호 값 넣기(아래) → V11 적용 뒤 V13 적용(파일 머리말 명령).
```bash
PW="$(openssl rand -base64 24 | tr -d '/+=\n')"; printf '%s' "$PW" | gcloud secrets versions add news-db-backend-dev-password --data-file=-; unset PW
```
- 만료 뒤 정리: V13 머리말의 "만료 정리" SQL(첫 줄 `GRANT news_backend_dev TO postgres;` 필수, Cloud SQL의 postgres는 슈퍼유저가 아님)로 로그인 계정만 지우고(표는 남음), `backend_dev_users = []`로 apply해서 만료된 바인딩을 지웁니다.
- **12/18 정리 완료**: 만료 정리 SQL로 `news_backend_dev`를 지웠고(표 5개의 주인은 `news_candidate_owner`로 남음), `backend_dev_users = []`로 apply해 비밀번호 Secret 읽기 권한 1개를 지웠습니다. `bastion_users`는 원래 있던 팀원이라 그대로 두었습니다.
- 배스천 권한은 만료가 없고 범위가 넓습니다(클러스터 접근 포함). 이번 계정을 위해 `bastion_users`에 **새로 추가한** 사람이면 만료 정리 때 `bastion_users`에서도 빼고 apply합니다.

## 비용과 끄는 법 (공식 가격 계산기로 확인 필요)
- **노드(VM)는 켜져 있는 시간만큼 과금**됩니다. 노드가 0개이면 노드 요금이 없습니다. 한 구역(zonal) 클러스터의 관리비는 월 무료 혜택 대상으로 알려져 있습니다(**[확인 필요]**).
- Cloud SQL(db-g1-small)과 배스천(e2-micro)은 켜져 있는 동안 계속 과금됩니다. 배스천의 외부 IP는 **임시 IP**라서 VM을 중지하면 IP 요금도 나오지 않습니다(고정 IP는 중지해도 요금이 나오기 때문에 쓰지 않습니다).
- **Cloud NAT** 요금은 세 가지입니다(공식 가격 문서 https://cloud.google.com/nat/pricing , 11/23 확인).
  - 게이트웨이: **NAT를 쓰는 VM 수**에 비례해 VM 1대당 시간당 $0.0014(32대에서 상한 $0.044). 외부 IP가 있는 배스천은 NAT를 쓰지 않으므로 세지 않습니다.
  - 데이터 처리: NAT를 지나는 데이터 1GiB당 $0.045(들어오고 나가는 양 모두). 인터넷 송신 요금은 따로 붙습니다.
  - 외부 IP: NAT가 쓰는 IP 1개당 시간당 $0.005.
  - 예: 고정 노드 2대 상시 + IP 1개면 시간당 약 $0.0078(한 달 약 $5.6)에 데이터 처리 요금이 더해집니다.
  - 노드가 0개이면 게이트웨이 요금과 데이터 처리 요금은 0입니다. 자동 할당(`AUTO_ONLY`) IP가 노드 0개일 때도 남아 과금되는지는 **[확인 필요]**입니다(`gcloud compute routers get-status news-rec-router --region asia-northeast3`로 확인). 비용을 확실히 0으로 하려면 NAT를 삭제합니다(아래 롤백 명령). 삭제하면 git sync와 외부 API 호출이 막힙니다.
- **Cloud SQL 켜기·끄기와 사양 바꾸기**(PR #53 리뷰): 켜고 끄는 값(`activation_policy`)은 코드가 무시하고 `gcloud`로 바꿉니다.
  - 끄기: `gcloud sql instances patch news-rec-pg --activation-policy=NEVER` (꺼 둔 동안 사양 요금은 없고 디스크·백업 요금만 남습니다)
  - 켜기: `gcloud sql instances patch news-rec-pg --activation-policy=ALWAYS`
  - **꺼 둔 상태에서 사양(`db_tier`)이나 `settings` 값을 바꾸고 `terraform apply`하면 400으로 실패합니다**("stopped and not started in the same operation", 11/17 18:23 실제 발생). Terraform은 켜는 값을 무시하므로 켜기를 함께 보내지 않기 때문입니다.
  - 꺼 둔 상태에서 사양을 바꾸는 순서: ① `gcloud sql instances patch news-rec-pg --tier=<새 사양> --activation-policy=ALWAYS`(켜기와 변경을 한 번에) ② `variables-platform.tf`의 `db_tier`를 같은 값으로 고치고 `terraform plan -target=google_sql_database_instance.news`가 `No changes`인지 확인 ③ 다시 끌 거면 끄기 명령
  - 사양을 바꾸면 인스턴스가 재시작되어 몇 분 동안 모든 서비스의 DB 연결이 끊깁니다.
  - 요금: db-g1-small은 켜져 있는 동안 시간당 과금됩니다. 서울 리전 정확한 금액은 **[확인 필요]**(공식 가격 계산기, 결제 화면)입니다. 지금은 피드·로그 수집이 상시 쓰므로 켜 둡니다.
- 배스천 중지: `gcloud compute instances stop news-rec-bastion --zone asia-northeast3-a`
- **노드 켜기와 끄기**(고정 풀): 코드는 `node_count` 변경을 무시하므로 `gcloud`로 조정합니다. 상태(Airflow·MLflow 기록, 모델)는 클러스터 밖(Cloud SQL, GCS, BigQuery)에 두는 것이 전제입니다. 예외: 관심사 수집기는 상태를 클러스터 안 디스크(PVC)에 둡니다(`k8s/behavior-collector/README.md`).
  - 끄기 전에: 베스천에서 `kubectl -n behavior-collector get jobs`로 수집 Job이 돌고 있는지 확인합니다. 돌고 있으면 세호 님께 알리고 Job을 `suspend: true`로 멈춘 뒤 끕니다(노드가 없으면 수집이 알림 없이 멈춤).
  - 끄기: `gcloud container clusters resize news-rec-gke --node-pool fixed --num-nodes 0 --zone asia-northeast3-a`
  - 켜기: `gcloud container clusters resize news-rec-gke --node-pool fixed --num-nodes 2 --zone asia-northeast3-a`
  - 작업용 `worker` 풀은 자동으로 늘고 줄어서(0~`gke_worker_max_nodes`) 따로 조정하지 않습니다.
- 클러스터 삭제: `terraform destroy -target=google_container_cluster.main` (몇 주 이상 안 쓸 때만. 노드 풀도 함께 지워집니다)
- Cloud SQL은 `deletion_protection`으로 보호됩니다. 지워야 하면 코드에서 값을 false로 바꾸고 apply한 뒤 destroy합니다.

## worker 노드 사양: 메모리형으로 변경 (이슈 #127)

**왜:** 12/12 02:30(KST) `train_pctr` 학습 파드가 3번 모두 메모리 부족(`OOMKilled`, 종료 코드 137)으로 실패해 모델 교체가 건너뛰어졌습니다. 학습 범위가 14일로 가득 차 training set이 149,234행이 되었고(12/9 73,092행에서 최대 2.5GB), Feast 피처를 붙이는 단계에서 파드 상한 5Gi를 넘었습니다. `e2-standard-2`(8GB)는 파드가 쓸 수 있는 메모리가 약 6Gi라 DAG 상한만 올려서는 들어가지 않습니다.

**무엇을:** `gke_worker_machine_type` 기본값 `e2-standard-2` → `e2-highmem-2`(2 vCPU·16GB). 병목이 CPU가 아니라 메모리라서 `e2-standard-4`(4 vCPU·16GB) 대신 메모리형을 씁니다. 학습 파드 메모리(requests·limits 모두 10Gi)는 data-ml-pipeline `dags/train_pctr.py`에서 바꿉니다. requests를 limits보다 낮게 두면 매시 작업 파드(각 2Gi)와 한 노드에 같이 올라간 뒤 노드 메모리가 모자랄 때 requests보다 많이 쓰는 학습 파드가 먼저 내보내집니다(`Evicted`). 같게 두면 겹칠 때 매시 작업 파드가 2번째 worker 노드로 갑니다(`gke_worker_max_nodes = 2` 안).

**순서(두 저장소):** ① 이 저장소 적용(노드 사양) → ② data-ml-pipeline 파드 상한 변경. ②가 먼저면 10Gi를 받아 줄 노드가 없어 학습 파드가 Pending으로 머물다 실패합니다.

**적용:**
- 로컬 `terraform.tfvars`에 `gke_worker_machine_type`이 있으면 기본값보다 우선하므로, 그 줄을 지우거나 같은 값으로 바꿉니다.
- `terraform plan`에서 바뀌는 것이 `google_container_node_pool.worker`뿐인지 확인합니다. 노드 사양 변경은 제자리 변경(새 사양 노드로 차례로 교체) 또는 노드 풀 교체(destroy 1·add 1)로 나올 수 있으며, 그 외 destroy는 0이어야 합니다.
- 적용 시각: worker 노드에서 도는 작업이 끊기지 않게 매시 작업이 끝난 뒤(:10 이후)에 하고, 02:30 학습 시간은 피합니다.
- 확인: `gcloud container node-pools describe worker --cluster news-rec-gke --zone asia-northeast3-a --format="value(config.machineType)"`가 `e2-highmem-2`인지, 다음 매시 작업 파드가 worker 노드에서 성공하는지 봅니다.

**되돌리기:** 기본값을 `e2-standard-2`로 되돌리고 `plan`·`apply`. worker 풀은 일이 없으면 노드 0대라 상주 서비스(Airflow·Valkey·MLflow·추론 서버) 영향이 없습니다. 단 data-ml-pipeline 파드 메모리가 이미 10Gi로 올라가 있으면 먼저 그쪽을 되돌립니다.

**비용 [추정]:** worker 노드는 매시 배치 작업과 매일 학습 동안 켜집니다(하루 약 12시간 추정). `e2-highmem-2`는 `e2-standard-2`보다 시간당 약 1.35배라 하루 0.3~0.4달러 늘어나는 것으로 봅니다(`e2-standard-4`는 약 2배). 적용 후 결제 화면으로 확인합니다.

**받아들인 설계 대가:** 메모리를 많이 쓰는 원인(Feast 피처를 한 번에 메모리로 가져오는 방식)은 그대로입니다. 나눠 가져오기는 발표 후 data-ml-pipeline 과제로 남깁니다.

## 자동 업그레이드 시간대와 동결 (이슈 #102)

**왜:** 12/6 12:39~13:20 GKE가 노드를 자동으로 업그레이드하면서 Pod가 다른 노드로 옮겨졌고, 메모리에만 있던 Valkey 피처가 비었습니다(키 28,216 → 517). 학습 Pod(`train_pctr`)도 단독 Pod라 노드에서 내보내지면 다시 뜨지 않고 실패합니다. 멘토 지시(12/8): 발표까지 자동 업그레이드가 일어나지 않게 한다.

**왜 auto_upgrade를 끄지 않나:** 클러스터가 릴리스 채널(`REGULAR`)에 있어서 노드 풀 `auto_upgrade`를 끌 수 없습니다. 그래서 **시간대**와 **제외 기간**으로 막습니다(`gke.tf`의 `maintenance_policy`).

| 설정 | 값 | 효과 |
| --- | --- | --- |
| 유지보수 시간대 | 매일 04:00~08:00 KST(19:00~23:00 UTC) | 02:30 학습(약 15분)과 겹치지 않음. 매시 작업과는 겹칠 수 있음(다음 정시에 다시 돔) |
| 제외 기간 | 12/10 09:00 ~ 2027-01-01 00:00 KST, 범위 `NO_UPGRADES` | 노드와 관리 영역 모두 minor·patch 자동 업그레이드 금지 |

공식 문서 근거([Maintenance windows and exclusions](https://cloud.google.com/kubernetes-engine/docs/concepts/maintenance-windows-and-exclusions), 12/10 확인):
- `No upgrades`는 관리 영역과 노드의 minor·patch 자동 업그레이드를 모두 막습니다. 최대 90일이며 중요한 patch를 놓치지 않도록 30일 미만을 권장합니다(이번 약 21일).
- 왜 관리 영역 patch까지 막나: 우리 클러스터는 한 구역(zonal)이라 관리 영역이 1대입니다. 관리 영역 patch 중 몇 분간 쿠버네티스 API를 쓸 수 없어 그 사이 Airflow가 작업 Pod를 만들지 못합니다. 발표 전에는 이것도 막고, 대가로 약 3주 동안 보안 patch가 늦어지는 것을 받아들입니다(1/1 이후 시간대 안에서 받음).
- 범위를 고르는 제외는 **릴리스 채널에 등록된 클러스터**만 쓸 수 있습니다(우리는 `REGULAR`).
- 제외 기간은 **92일 동안 최소 48시간**의 유지보수 시간을 남겨야 합니다(이번 제외는 약 21일).
- **심각한 보안 취약점**은 GKE가 정책을 무시하고 진행할 수 있고, **지원 종료** 시점에는 자동 업그레이드가 일어납니다. 노드 **자동 복구(auto-repair)** 는 시간대·제외와 별개로 동작합니다.

적용(WSL, `terraform/envs/dev`): 원칙은 PR #48·#51이 main에 들어가 main의 `plan` 차이가 이 변경뿐일 때 적용하는 것입니다. 그 전에는 main 전체 `plan`이 두 PR의 리소스를 지우려 하므로(12/8 plan: 12 destroy) 반드시 클러스터만 대상으로 봅니다. 두 PR은 12/12에 main에 머지되었으므로, 이제는 전체 `plan`에서 destroy가 0인지 먼저 확인하고 적용합니다.

```bash
terraform plan -target=google_container_cluster.main
```

- 기대 결과: `google_container_cluster.main`이 **update in-place**(`~`)이고 `maintenance_policy`만 추가. `must be replaced`가 보이면 멈춥니다.
- 확인: `gcloud container clusters describe news-rec-gke --zone asia-northeast3-a --format='yaml(maintenancePolicy)'`
- 되돌리기: `maintenance_policy` 블록을 지우고 같은 방식으로 apply → GKE가 다시 아무 시각에나 업그레이드합니다.
- 비용: 설정 자체에는 비용이 없습니다 **[추정]**.

## 문제가 생기면
| 증상 | 확인 |
|---|---|
| `Permission denied` / API가 꺼져 있음 | 방금 켠 API는 반영에 몇 분 걸립니다. 잠시 뒤 다시 `apply` |
| 배스천 SSH 거부 | `bastion_users`에 내 계정이 있는지, apply 했는지 확인 |
| `kubectl`이 시간 초과 | 내 컴퓨터가 아니라 **배스천 안에서** 실행하는지, `--internal-ip` 옵션을 붙였는지 확인 |
| 파드가 `ImagePullBackOff` | 이미지가 `dockerhub-mirror`(또는 `news-rec`) 주소인지 확인. Docker Hub가 아닌 레지스트리의 이미지는 받지 못할 수 있음 |
| 이미 같은 이름의 Cloud SQL이 있다 | 삭제된 인스턴스 이름은 일정 기간 다시 쓸 수 없습니다. `name_prefix`를 바꾸거나 기다립니다 |
| `helm`에서 `attempting to grant RBAC permissions not currently held` | 설치 계정(베스천)이 새 Role에 담긴 권한을 RBAC로 갖지 않았다는 뜻입니다. `bastion-rbac.tf`의 `container.roles.escalate`·`bind`를 확인하세요(IAM 반영에 1~2분) |
| `helm upgrade`에서 `updates to statefulset spec ... forbidden` | 디스크 크기 같은 바꿀 수 없는 값이 실행 중인 것과 다릅니다. 값 파일 대신 `--reuse-values --set <키>=<값>`으로 실제 설치된 값을 재사용합니다 |

## 로깅 서버 Cloud Run (이슈 #58)

`logging-server-run.tf`가 만드는 것: 공유 토큰 Secret `logging-api-token`(값 제외)과 읽기 권한 2개(`logging-server`, `news-feed-run`), 배포 계정 `logging-deploy`와 권한 4개(WIF, 이미지 쓰기, `logging-server` 계정 사용, 서비스 갱신), Cloud Run `logging-server`, 호출 권한(`news-feed-run`만).

- **호출 인증**: 인그레스는 모든 경로 허용이지만 IAM 인증이 필요합니다. 호출 쪽은 Cloud Run ID 토큰(`X-Serverless-Authorization` 헤더)과 앱 공유 토큰(`Authorization: Bearer`)을 둘 다 보냅니다. ID 토큰의 audience는 출력 `logging_server_url`입니다.
- **이미지**: 최초 이미지(`8bacd79` 태그)만 사람이 올리고, 이후는 frontend workflow(`logging-fastapi.yml`)가 커밋 SHA 태그로 갱신합니다. Terraform은 이미지 변경을 무시합니다(`ignore_changes`).
- **인그레스를 모든 경로로 둔 이유**(PR #68 리뷰): 호출하는 `news-feed`는 VPC 연결이 `private-ranges-only`라, `*.run.app` 공개 주소로 가는 요청은 VPC가 아니라 인터넷으로 나갑니다. 그래서 `internal`로 바꾸면 `news-feed` 호출이 막힙니다. 대신 `allUsers` 호출 권한은 없고 `news-feed-run`만 `run.invoker`라, ID 토큰 없는 요청은 403입니다(11/23 확인). 내부 전용으로 좁히려면 `news-feed` 송신을 `all-traffic`으로 바꾸는 등 별도 검토가 필요합니다.
- **토큰 교체 순서**: 두 서비스 모두 Secret `latest`를 **인스턴스가 시작할 때** 읽습니다. 새 버전을 추가해도 떠 있는 인스턴스는 옛 값을 씁니다. 앱이 토큰을 하나만 받으므로 ① `gcloud secrets versions add logging-api-token` ② `logging-server` 새 리비전 ③ 바로 이어 `news-feed` 새 리비전 순서로 진행하고, ②~③ 사이 짧은 동안은 로그 저장이 401로 실패할 수 있습니다. **롤백**(문제가 생기면): 두 서비스가 `latest`를 읽으므로 옛 버전을 다시 켜기만 해서는 돌아가지 않습니다(새 버전이 계속 `latest`). 옛 버전 **번호를 지정해** 같은 순서로 재배포합니다. ① 옛 번호 확인: `gcloud secrets versions list logging-api-token` ② `gcloud run services update logging-server --region asia-northeast3 --update-secrets=LOGGING_TOKEN=logging-api-token:<옛 번호>` ③ 바로 이어 `news-feed`도 같은 옵션(`LOGGING_TOKEN=logging-api-token:<옛 번호>`)으로 재배포 ④ 확인: `news-feed`에서 로그 저장 요청이 `logging-server`에 200으로 들어가는지(`logging-server` 요청 로그에 401이 없는지) 봅니다. 원인을 고친 뒤에는 두 서비스를 다시 `latest`로 돌립니다(`--update-secrets=LOGGING_TOKEN=logging-api-token:latest`). 그대로 두면 Terraform 코드(`version = "latest"`)와 달라집니다. 새 버전을 `disable`하는 방법은 쓰지 않습니다. `latest`가 꺼진 버전을 가리키면 새 인스턴스가 Secret을 읽지 못해 뜨지 않을 수 있습니다.
- **frontend 저장소 변수**(logging-production 환경): `GCP_WORKLOAD_IDENTITY_PROVIDER`=`projects/<프로젝트 번호>/locations/global/workloadIdentityPools/github/providers/github`, `GCP_DEPLOY_SERVICE_ACCOUNT`=출력 `logging_deploy_service_account`, `LOGGING_IMAGE`=출력 `logging_server_image`, `GCP_PROJECT`, `RUN_REGION`.

### 적용 순서 (WSL, `terraform/envs/dev`)

**새 프로젝트에서 처음부터 만들 때**(계정 교체 등): Cloud SQL 인스턴스·`logging-api-database-url` Secret·`logging-server`의 `cloudsql.client`(PR #53) → 아래 1차 → Secret 값·최초 이미지 → 2차 순서입니다. 이 파일은 PR #53 리소스를 이름 문자열로 참조해서 Terraform이 순서를 알지 못합니다. #53 머지 뒤 리소스 참조로 바꾸는 일은 후속 이슈 #93으로 남겼습니다.

Cloud Run 리비전은 Secret 값과 이미지가 있어야 뜨므로 두 번에 나눠 적용합니다. 이 state에는 머지 전 PR의 리소스가 있어 전체 plan을 쓰지 않고 `-target`만 씁니다.

1. 1차(7개 추가): `terraform plan -out tfplan-58a -target=google_secret_manager_secret.logging_api_token -target=google_secret_manager_secret_iam_member.logging_token_server -target=google_secret_manager_secret_iam_member.logging_token_caller -target=google_service_account.logging_deploy -target=google_service_account_iam_member.logging_deploy_wif -target=google_artifact_registry_repository_iam_member.logging_deploy_writer -target=google_service_account_iam_member.logging_deploy_act_as` → `terraform apply tfplan-58a`
2. Secret 값(48자 무작위, 화면에 남기지 않음): `openssl rand -base64 36 | tr -d '\n' | gcloud secrets versions add logging-api-token --data-file=-`
3. 최초 이미지: frontend 커밋 `8bacd79`의 `services/logging-server`를 꺼내 빌드하고 `<logging_server_image>:8bacd79`로 push합니다(`gcloud auth configure-docker asia-northeast3-docker.pkg.dev` 먼저).
4. 2차(3개 추가): `terraform plan -out tfplan-58b -target=google_cloud_run_v2_service.logging_server -target=google_cloud_run_v2_service_iam_member.logging_deploy_run -target=google_cloud_run_v2_service_iam_member.logging_invoker_news_feed` → `terraform apply tfplan-58b`
5. 확인: `curl -H "X-Serverless-Authorization: Bearer $(gcloud auth print-identity-token)" "$(terraform output -raw logging_server_url)/health"`

### 되돌리기

위 두 묶음의 `-target`으로 `terraform destroy`(2차 먼저). Secret을 지우면 값도 사라지므로 다시 만들 때는 2번부터 반복합니다. 데이터는 Cloud SQL `behavior_logs`에 있어 서비스를 지워도 남습니다.

## 뉴스 WAS Cloud Run 최소 인스턴스 (이슈 #119)

`news-feed`(뉴스 WAS, Cloud Run)는 이 Terraform이 아니라 backend 저장소 CD가 관리합니다. 아래 값은 `gcloud`로 직접 바꿨으므로 여기에 기록합니다.

- **적용**: 12/11 13:23 KST, `gcloud run services update news-feed --region asia-northeast3 --min-instances 1` → 리비전 `news-feed-00045-8bq`. 확인 결과 `autoscaling.knative.dev/minScale: '1'`, `maxScale: '3'`(13:31 확인).
- **이유**(태원 님 제안): backend PR #41은 앱이 켜질 때 DB 연결 1개를 미리 만든다(`min_size=1`, 최대 4). 최소 인스턴스가 0이면 요청이 없을 때 인스턴스가 꺼지면서 그 연결도 사라지고, 다음 첫 요청이 콜드 스타트(컨테이너 시작 + 연결 생성)를 다시 겪는다. 최소 1은 그 효과를 유지한다. 시작 CPU 부스트(`startup-cpu-boost`)는 이전부터 켜져 있었다.
- **덮어쓰기 여부**: backend CD(`cd.yml`)는 `gcloud run services update --container fastapi --image`로 이미지만 바꾸므로 이 값은 다음 배포에도 유지된다.
- **DB 연결 수**: 바뀌지 않는다. 최대 인스턴스 3 × 풀 최대 4 = 최대 12개(Cloud SQL `max_connections` 50 안).
- **비용(설계 대가)**: 인스턴스 1개가 요청이 없어도 대기 상태로 과금된다. 컨테이너 3개 합계 3 vCPU·1GiB(fastapi 1000m/512Mi, 나머지 두 컨테이너 각 1 vCPU/256Mi). CPU를 요청 처리 때만 받는 방식(`cpu-throttling` 기본값)이라 대기 중에는 낮은 대기 단가가 붙는다. 대기 단가를 vCPU·GiB 초당 약 $0.0000025로 보면 한 달 약 $26, 발표까지 약 6일이면 약 $5 수준이다(**[확인 필요]**: 서울 리전 단가는 공식 가격 계산기·결제 화면으로 확인).
- **전후 비교**(Cloud Run 콘솔 → `news-feed` → 측정항목, 기준 시각 12/11 13:23 KST): 요청 지연 시간 p99, 컨테이너 시작 지연 시간, 인스턴스 수, 청구 가능 인스턴스 시간. 수집기가 멈춰 트래픽이 거의 없으므로 같은 시간대·같은 부하(가상 독자 또는 k6)를 준 구간끼리 비교한다.
- **확인**: `gcloud run services describe news-feed --region asia-northeast3 --format=yaml | grep -E "minScale|maxScale"`
- **되돌리기**: `gcloud run services update news-feed --region asia-northeast3 --min-instances 0`(새 리비전이 만들어지고 대기 인스턴스가 사라진다). 발표(12/17) 뒤 유지할지 0으로 되돌릴지 정한다.

## MLflow 기록 저장소 (임시 예외)
위 설명의 "상태는 클러스터 밖(Cloud SQL, GCS, BigQuery)에 둔다"는 전제에 **현재 MLflow 기록은 예외**입니다. 실험 기록과 모델 버전은 클러스터 디스크(PVC)의 SQLite 파일에 있어서 노드를 꺼도 남지만 PVC를 지우면 사라집니다. 롤백과 백업은 `k8s/mlflow/README.md`를 보세요. Cloud SQL로 옮기는 것은 후속 작업입니다.

## Feast registry와 BigQuery 권한 (이슈 #57)
`feast-registry.tf`와 `storage.tf`의 수명 규칙이 만듭니다.
- **registry 위치**: `<프로젝트-ID>-model-artifacts` 버킷의 `feast/registry.pb`입니다.
- **권한(모두 `feast/` 경로의 객체에 한정, 조건부 권한)**:
  - 로컬 `feast apply`를 실행하는 사람(변수 `feast_registry_users`): 읽기·쓰기(`roles/storage.objectUser`)
  - Airflow materialize 작업(서비스 계정 `airflow`): 읽기·쓰기(`roles/storage.objectUser`). 파드가 이 권한을 쓰려면 `airflow-task` 연결(PR #45)이 먼저 필요합니다.
  - 추론 서버(새 서비스 계정 `inference-server`): 읽기만(`roles/storage.objectViewer`). Workload Identity 연결은 추론 서버를 올릴 때 추가합니다.
  - 조건이 객체 이름에 걸려 있어서, 경로를 알고 있는 객체의 읽기·쓰기만 됩니다. 목록 조회(`ls`)는 이 조건과 맞지 않아 막힐 수 있습니다(미확인).
- **버킷 메타데이터 조회**: Feast 0.68.0 GCS registry는 읽기·쓰기 전에 `get_bucket`을 불러 `storage.buckets.get`이 필요합니다. 객체 경로 조건(`feast/`)에는 걸리지 않으므로 이 권한 하나만 담은 커스텀 역할(`news_rec_bucket_metadata_reader`)을 위 세 주체에 조건 없이 줍니다. 버킷 설정만 보이고 객체 목록·내용은 보이지 않습니다(PR #64 리뷰, 11/23).
- **수명 규칙**: 이 버킷은 versioning이 켜져 있습니다(버킷 단위 설정). **`feast/` 경로에서** 덮어써서 밀려난 옛 버전만 **30일 뒤 자동 삭제**됩니다(registry를 이전 세대로 되돌리는 용도, `matches_prefix`). 프로젝트 종료(12/23)까지의 기간을 덮는 값입니다. MLflow 모델 파일(`mlflow/`) 등 다른 경로의 옛 버전은 지우지 않습니다. 처음(11/20)에는 버킷 전체에 걸었다가 PR #64 리뷰로 11/23에 좁혔습니다(그 사이 30일이 지나지 않아 지워진 것은 없음).
- **BigQuery**: 서비스 계정 `airflow`에 데이터셋 `dev_yoonmo`의 읽기·쓰기(`roles/bigquery.dataEditor`)와 프로젝트의 쿼리 실행 권한(`roles/bigquery.jobUser`)을 줍니다.
- **변수 파일에 추가할 것**(`terraform.tfvars`, 커밋하지 않음): `feast_registry_users = ["<구글-계정>"]`
- **적용**: state에 병합 전 PR의 리소스가 있어서 전체 plan은 사용하지 않고 `-target`으로 이 PR의 리소스만 plan·apply합니다.
- **롤백**: 이 PR을 되돌린 뒤 같은 `-target`으로 apply하면 권한이 사라집니다. 수명 규칙을 지우면 이후로는 옛 버전이 쌓입니다. 이미 삭제된 옛 버전은 복구되지 않습니다.
- **비용**: 서비스 계정과 IAM은 무료이고, 옛 버전은 KB 단위 파일이라 저장 비용은 사실상 없습니다.
