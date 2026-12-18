# 복원 런북 — 12/18 상태를 새 GCP 프로젝트로 되살리기

- **상태: 한 번도 실행해 보지 않은 순서표입니다.** 실제로 해 보면서 고칩니다. **[확인 필요]** 표시는 검증하지 않은 부분입니다.
- **배경**: 2026-12-18에 데이터를 백업한 뒤 GCP 프로젝트 `final-project-513508`를 삭제했습니다(`DELETE_REQUESTED`). 그 프로젝트에 있던 리소스(Terraform 밖 리소스, Artifact Registry 이미지, tfstate 버킷 포함)는 모두 멈췄습니다.
- **30일 안(약 2027-01-17까지)이면 이 런북 대신** 프로젝트를 그대로 되돌릴 수 있습니다. 프로젝트 owner가 실행합니다.
  ```bash
  gcloud projects undelete final-project-513508
  ```
  되돌린 뒤에는 Cloud SQL 켜기 → 배스천 켜기 → fixed 노드 2대 → 추론 서버 Service 적용 → DAG unpause 순서로 켭니다(`terraform/envs/dev/README-platform.md` 「비용과 끄는 법」).
- 이 런북에서 쓰는 것:
  1. GitHub 저장소 5개
  2. 백업 폴더(팀원에게 뷰어로 공유한 구글 드라이브 「newsrec-backup-1218」)
  3. 이 순서표
- 백업에 없는 것:
  - Secret 값: 새로 만들거나 주인에게 받습니다.
  - Cloud Logging 운영 로그
  - Airflow 실행 이력(airflow 메타 DB는 덤프하지 않음)
  - Valkey 캐시: 매시 materialize가 다시 채웁니다.
  - 컨테이너 이미지: 각 저장소에서 다시 빌드합니다.
- 아래에서 `<새-ID>`는 새 프로젝트 ID, `final-project-513508`은 옛 ID입니다.

## 전체 순서와 이유

```mermaid
flowchart TD
  B0["0. 백업 내려받기·검증·풀기"] --> P0["0-1. 새 프로젝트·결제 연결<br/>(사람, 콘솔)"]
  P0 --> P1["1. 프로젝트 ID 바꾸기<br/>저장소 파일 + tfvars"]
  P1 --> P2["2. bootstrap apply<br/>state 버킷"]
  P2 -- "state를 둘 곳이 있어야" --> P3["3. envs/dev apply<br/>네트워크·GKE·SQL·버킷·IAM"]
  P3 -- "Secret 껍데기가 생겨야" --> P4["4. Secret 값 넣기"]
  P4 -- "비밀번호가 있어야 계정 생성" --> P5["5. DB 계정 만들기"]
  P3 --> PX["5-1. DB 접속 길<br/>노드 2대 → namespace airflow → cloud-sql-proxy"]
  P5 --> P6["6. pg_restore + SQL 확인"]
  PX -- "5433 터널이 있어야 접속" --> P6
  P3 --> P7["7. 이미지 빌드·push"]
  P6 --> P8["8. 클러스터 설치<br/>Helm → k8s"]
  P7 -- "이미지가 있어야 Pod가 뜸" --> P8
  P8 --> P9["9. GCS·BigQuery·MLflow 복원"]
  P9 --> P10["10. 팀원 서비스 재배포<br/>news-feed·수집기"]
  P10 --> P11["11. DAG unpause + 한 바퀴 확인"]
```

| 화살표 | 왜 이 순서인가 |
| --- | --- |
| 2 → 3 | envs/dev는 state를 bootstrap이 만든 GCS 버킷에 둡니다. 버킷이 없으면 `terraform init`이 실패합니다. |
| 3 → 4 | Terraform은 Secret의 껍데기만 만들고 값은 넣지 않습니다. 껍데기가 있어야 값을 넣을 수 있습니다. |
| 5 → 6 | 복원할 때 접속하는 로그인 계정(`postgres`, `logging_api`)이 먼저 있어야 합니다. |
| 5-1 → 6 | 내 PC에서 DB로 가는 길은 클러스터 안 `cloud-sql-proxy`를 거칩니다. 고정 노드는 기본 0대(`gke_fixed_node_count`)라서 먼저 늘려야 하고, 프록시 매니페스트는 `airflow` 네임스페이스가 있어야 적용됩니다(PR #133 리뷰). |
| 7 → 8 | 12/18 프로젝트 삭제로 이미지 저장소도 사라졌습니다. 이미지가 없으면 Pod가 `ImagePullBackOff`로 멈춥니다. |
| 6 → 10 | news-feed는 시작할 때 DB 연결 풀을 먼저 엽니다. DB가 없으면 시작하지 못합니다(10단계). |

## 0. 백업 내려받기·검증·풀기
드라이브 「newsrec-backup-1218」의 파일을 한 폴더에 내려받습니다.
- `db.tar`, `bq.tar`, `gcs.tar`, `snapshot-1218.tar`, `mlflow.db`, `SHA256SUMS.txt`
- `news-feed-run.yaml`, `logging-server-run.yaml`, `BACKUP-README.md`

```bash
cd ~/newsrec-backup-1218
```
```bash
sha256sum -c SHA256SUMS.txt
```
→ 5개 모두 `OK`여야 합니다.
```bash
for f in db.tar bq.tar gcs.tar snapshot-1218.tar; do tar -xf "$f"; done
```
→ `db/`, `bq/`, `gcs/`, `snapshot-1218/` 폴더가 생깁니다. 아래 경로는 모두 이 폴더 기준입니다. 파일별 내용은 `BACKUP-README.md`에 있습니다.

## 0-1. 새 프로젝트 (사람)
- 콘솔에서 프로젝트를 만들고 결제 계정을 연결합니다.
- 프로젝트 소유자 계정으로 WSL에서 `gcloud auth application-default login`을 실행합니다.

## 1. 프로젝트 ID 바꾸기 (이슈 → 브랜치 → PR)
옛 ID가 적힌 파일을 찾습니다.
```bash
grep -rln 'final-project-513508' --exclude-dir=.git --exclude-dir=.terraform ~/infra
```
- 12/18 기준 13개입니다: `docker/airflow/Dockerfile`, `docker/ml-work.md`, `docs/restore-runbook.md`(이 문서), `helm/airflow/README.md`, `helm/airflow/values.yaml`, `k8s/behavior-collector/README.md`, `k8s/cloud-sql-proxy/cloud-sql-proxy.yaml`, `k8s/inference-server/inference-server.yaml`, `k8s/mlflow/README.md`, `k8s/mlflow/mlflow.yaml`, `sql/behavior_logs/README.md`, `terraform/envs/dev/README-platform.md`, `README.md`. 문서는 기록이라 그대로 두고, 설정 파일만 바꿉니다.
- 다른 저장소(frontend·backend·data-ml-pipeline)도 같은 방법으로 찾습니다 **[확인 필요]**.

tfvars는 `terraform.tfvars.example`을 복사해 만듭니다(커밋하지 않음).
```bash
cp ~/infra/terraform/envs/dev/terraform.tfvars.example ~/infra/terraform/envs/dev/terraform.tfvars
```
- `project_id`를 `<새-ID>`로 바꿉니다.
- 사람 목록(`bastion_users`, `data_ml_users`, `feast_registry_users`, `inference_model_uploaders`, `behavior_collector_secret_writers`)은 새 팀 구성에 맞게 채웁니다.
- `backend_dev_users`는 비워 둡니다(기한부 계정은 12/18 정리 완료).

**운영 값과 맞추기:** 백업 `snapshot-1218/running-images.tsv`가 12/18에 실제로 돌던 이미지입니다. 저장소의 이미지 태그를 이 값과 비교합니다.
- 추론 서버 태그 `a49f774`는 이 런북 PR에서 저장소에 반영했습니다.
- Airflow 작업 이미지는 Airflow Variable(`*_work_image`, 8단계)에 있습니다.

## 2. bootstrap
```bash
cd ~/infra/terraform/bootstrap
```
변수 파일을 **먼저** 만들고 `project_id`를 `<새-ID>`로 고칩니다(커밋하지 않음).
```bash
cp terraform.tfvars.example terraform.tfvars
```
```bash
terraform init
```
```bash
terraform apply
```
→ state는 이 폴더의 로컬 파일이고, 커밋하지 않습니다.

## 3. envs/dev
```bash
cd ~/infra/terraform/envs/dev
```
1단계에서 만든 `terraform.tfvars`가 이 폴더에 있어야 합니다.

썸네일 버킷을 **apply 전에** 만듭니다. 이 버킷은 Terraform 밖(11/10 gcloud로 생성, `news-generator.tf` 주석)인데, `news-generator.tf`가 이 버킷에 IAM(`airflow_thumbnails`)을 붙이므로 버킷이 없으면 apply가 404로 일부 실패합니다(PR #133 리뷰).
```bash
gcloud storage buckets create gs://<새-ID>-news-thumbnails --location=asia-northeast3 --uniform-bucket-level-access --project <새-ID>
```
```bash
terraform init -backend-config="bucket=<새-ID>-tfstate"
```
```bash
terraform plan
```
```bash
terraform apply
```
- 공개 읽기 설정이 있었는지는 **[확인 필요]**입니다(백업에 버킷 설정이 없습니다). 화면에서 썸네일이 안 보이면 frontend 저장소의 이미지 주소 방식을 확인합니다.

## 4. Secret 값 넣기
Terraform이 껍데기를 만드는 Secret은 코드에서 찾습니다.
```bash
grep -rhn 'secret_id *= *"' ~/infra/terraform/envs/dev/*.tf
```
- 12/18 기준: `behavior-collector-state-key`, `logging-airflow-db-password`, `logging-api-database-url`, `logging-api-db-password`, `logging-api-token`, `news-db-ml-reader-password`, `news-db-password`, `news-db-ranker-password`, `openrouter-api-key`(+ 기한부 `news-db-backend-dev-password`는 만들지 않아도 됨).
- 코드 밖 Secret은 직접 만듭니다 **[확인 필요: 만든 사람·방법]**.
  - `news-db-admin-password`: Cloud SQL postgres 비밀번호
  - `news-reader-cookie-secret`, `behavior-collector-simulator-token`: news-feed가 씁니다(백업 `news-feed-run.yaml`의 `secretKeyRef`)
- 비밀번호는 새로 만듭니다(`README-platform.md`의 `openssl rand` 방식). OpenRouter 키처럼 외부 키는 키 발급자에게 받습니다.

## 5. DB 계정 만들기
- 필요한 계정 목록은 백업 `db/db-roles.txt`입니다(`cloudsql*`는 Cloud SQL이 스스로 만듦).
- 로그인 계정은 `gcloud sql users create <계정> --instance=news-rec-pg --password=…`로 만듭니다(`README-platform.md` 「DB 사용자 만들기」).
- 로그인 불가 그룹(`news_candidate_owner`, `news_readonly` 등)은 `sql/` 아래 V 파일이 만듭니다(6단계).

## 5-1. DB 접속 길 만들기
내 PC → 배스천 → 클러스터 안 `cloud-sql-proxy` → Cloud SQL 순서로 갑니다. 그래서 프록시를 DB 복원 **전에** 띄웁니다(나머지 클러스터 설치는 8단계).
1. 고정 노드 2대로 늘리기(내 PC). 코드 기본값이 0대입니다.
```bash
gcloud container clusters resize news-rec-gke --node-pool fixed --num-nodes 2 --zone asia-northeast3-a --project <새-ID> --quiet
```
2. 배스천 셸에서 네임스페이스를 만들고 프록시를 적용합니다. `cloud-sql-proxy.yaml`은 `namespace: airflow`를 쓰지만 Namespace 객체는 들어 있지 않습니다.
```bash
kubectl create namespace airflow
```
```bash
kubectl apply -f k8s/cloud-sql-proxy/cloud-sql-proxy.yaml
```
```bash
kubectl -n airflow rollout status deploy/cloud-sql-proxy
```
3. 터널: `README-platform.md` 「백엔드 개발용 기한부 DB 계정」의 접속 1~2단계(배스천 SSH 터널 → `kubectl -n airflow port-forward svc/cloud-sql-proxy 5433:5432`)로 내 PC 5433을 엽니다.

## 6. 데이터 복원
- **pg_restore는 18 이상**이어야 합니다(`pg_restore --version`). 12/18 덤프를 pg_dump 18.7로 만들었기 때문에, 더 낮은 버전은 파일 머리말을 못 읽고 `unsupported version` 오류를 냅니다. 서버는 PostgreSQL 16이어도 됩니다.
```bash
PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password --project <새-ID>)" pg_restore --no-owner --no-privileges --role=postgres -d "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" ~/newsrec-backup-1218/db/newsdb.dump
```
```bash
PGPASSWORD="$(gcloud secrets versions access latest --secret=logging-api-db-password --project <새-ID>)" pg_restore --no-owner --no-privileges --role=logging_api -d "host=127.0.0.1 port=5433 dbname=behavior_logs user=logging_api" ~/newsrec-backup-1218/db/behavior_logs.dump
```
- behavior_logs는 `logging_api` 계정으로 복원합니다. 이 DB의 표 주인이 `logging_api`입니다(`sql/behavior_logs/README.md`).
- `--no-owner`: 덤프 속 표 주인 설정을 무시하고, 접속한 계정이 주인이 됩니다(newsdb는 모두 `postgres` 소유가 됨).
- `--no-privileges`: 덤프 속 GRANT 문을 건너뜁니다. 그룹(`news_readonly`, `news_candidate_owner` 등)은 복원 **뒤에** V 파일이 만들기 때문에, 이 옵션이 없으면 `role "…" does not exist` 오류가 여러 건 나고 pg_restore가 0이 아닌 코드로 끝납니다. 데이터는 들어가지만 실패처럼 보여 헷갈립니다(PR #133 리뷰).
- 복원 뒤 권한·주인은 `sql/newsdb`, `sql/behavior_logs`의 V 파일 중 그룹 생성·GRANT·OWNER 부분을 다시 실행해 맞춥니다.
  - 예: V11 후보선정 표 5개는 복원 직후 주인이 `postgres`입니다. 이대로면 `news_candidate_owner`로 동작하는 계정이 그 표의 구조를 바꾸거나 인덱스를 만들 수 없습니다(주인만 가능). Cloud SQL의 `postgres`는 슈퍼유저가 아니라서, 주인을 넘기려면 먼저 `GRANT news_candidate_owner TO postgres;` 뒤 `ALTER TABLE … OWNER TO news_candidate_owner;`를 합니다.
  - 어떤 V 파일을 다시 돌릴지는 복원 시험에서 정합니다 **[확인 필요]**.
  - V13은 `news_backend_dev`를 만들므로 돌리지 않고, 그룹 부분만 씁니다.
- 확인: `sql/newsdb/checks/candidate_verify.sql`.
- 12/18 덤프에 든 표: newsdb 14개(`news_articles`, `article_embeddings`, `news_impressions` 등), behavior_logs 7개(`behavior_logging.action_records`, `served_records` 등).

## 7. 이미지 빌드·push
- 12/18 프로젝트 삭제로 Artifact Registry 이미지도 사라졌습니다. 각 저장소에서 다시 빌드해 `asia-northeast3-docker.pkg.dev/<새-ID>/news-rec/…`로 push합니다.
- 태그는 `snapshot-1218/running-images.tsv`와 같은 값을 씁니다. 추론 서버 `a49f774` 같은 태그는 data-ml-pipeline 커밋 기준으로 붙였습니다 **[확인 필요: 저장소별 태그 규칙]**.
- Docker Hub 복사본(dockerhub-mirror)은 Airflow·Valkey 차트 이미지용입니다 **[확인 필요: 복사 절차는 README-platform.md 설계 결정 절]**.

## 8. 클러스터 설치 (배스천)
1. `cloud-sql-proxy`와 `airflow` 네임스페이스는 5-1단계에서 이미 만들었습니다(아래 Airflow 설치의 `kubectl create namespace airflow`는 `AlreadyExists`가 나와도 됩니다).
2. Airflow: `helm/airflow/README.md` 설치 절차(namespace·git 자격 Secret → `helm upgrade --install … -f helm/airflow/values.yaml`). 값 차이는 백업 `snapshot-1218/helm-values-airflow.yaml`(12/18 rev 18, 차트 airflow-1.22.0, Airflow 3.2.2)과 비교합니다. **이슈 #130 전이면 post-renderer에 주의합니다.**
3. Airflow Variable 복원: `snapshot-1218/airflow-variables.json`(27개)에서 프로젝트 ID가 든 값(이미지 주소, `gcp_project_id`, `raw_gcs_bucket`, `feast_registry_path`, `*_password_secret` 경로 등)을 `<새-ID>`로 바꾼 뒤 `airflow variables import`를 실행합니다. 비밀번호 값은 들어 있지 않습니다(`*_password_secret`은 Secret Manager **경로**만 담음).
4. Valkey: `helm/valkey/README.md`. 값은 `snapshot-1218/helm-values-valkey.yaml`(차트 valkey-0.12.1, Valkey 9.1.3)과 비교합니다.
5. `k8s/news-generator/pvc.yaml`, `k8s/mlflow/mlflow.yaml`, `k8s/inference-server/*.yaml`, `k8s/behavior-collector/behavior-collector.yaml`을 적용합니다.
- 전체 k8s 객체는 `snapshot-1218/k8s-objects.yaml`에 있습니다(Secret 제외, GKE 관리형 모니터링의 TLS 개인 키는 `REDACTED`로 바꿈). 저장소 매니페스트와 다르면 참고합니다.

## 9. 파일 복원
GCS:
```bash
gcloud storage cp -r ~/newsrec-backup-1218/gcs/final-project-513508-model-artifacts/* gs://<새-ID>-model-artifacts/
```
```bash
gcloud storage cp -r ~/newsrec-backup-1218/gcs/final-project-513508-raw-logs/* gs://<새-ID>-raw-logs/
```
```bash
gcloud storage cp -r ~/newsrec-backup-1218/gcs/final-project-513508-news-thumbnails/* gs://<새-ID>-news-thumbnails/
```
- raw-logs 백업에는 `bq-export-1218/`이 없습니다(BigQuery 내보내기는 `bq/`에 따로 있음).

BigQuery: 백업 `bq/bq-export-1218/<데이터셋.표>/`에 표마다 폴더가 하나씩 있습니다. 파일 형식이 두 가지입니다.
- `part-*.parquet`(14개 표): Parquet은 스키마를 함께 담고 있어서 `bq load --source_format=PARQUET`로 바로 불러옵니다.
- `part-*.json.gz`(4개 표: `clean.orphan_actions`, `clean.rejected_actions`, `raw.actions`, `raw.served`): JSON 타입 열이 있어서 Parquet 내보내기가 실패했던 표입니다("Type JSON is not currently supported"). 줄마다 JSON 한 개(NDJSON)인 형식이라 타입 정보가 없습니다. 그래서 `bq/schema/<표>.json`의 `.schema.fields`를 스키마 파일로 넘겨 `bq load --source_format=NEWLINE_DELIMITED_JSON`으로 불러옵니다 **[확인 필요: 실제 명령은 복원 시험에서 확정]**.
- 파티션·클러스터 설정은 `bq/schema/<표>.json`의 `timePartitioning`·`clustering`을 보고 맞춥니다. 데이터셋 설정은 `bq/schema/dataset-<데이터셋>.json`에 있습니다(agg·train은 빈 데이터셋).
- DAG가 다시 만드는 표(clean·feat 등)는 복원하지 않고 DAG로 다시 만들어도 됩니다.

MLflow:
- `mlflow.db`(sha256 `0bf699403c5ece513159f43260415237e958f1fcf47a818461f933964c13880f`)를 배스천 → Pod 디스크 `/mlflow/data/`로 `kubectl cp`한 뒤 Pod를 재시작합니다.
- **버킷 주소는 고칠 필요가 없습니다(12/18 확인).** `mlflow.db` 안의 위치는 모두 `mlflow-artifacts:/<실험>/models/<모델ID>/artifacts` 형식(서버가 대신 저장하는 프록시 방식)이라 버킷 주소가 DB에 없습니다. 실제 버킷은 `k8s/mlflow/mlflow.yaml`의 `--artifacts-destination` 한 줄이 정합니다. 그 줄의 버킷 이름만 `<새-ID>-model-artifacts`로 바꾸고, 파일은 위 GCS 복사로 같은 경로(`mlflow/`)에 올리면 됩니다.
- Feast registry(`model-artifacts` 버킷의 `feast/`)도 위 GCS 복사로 돌아옵니다. 경로는 Airflow Variable `feast_registry_path`에 있으므로 8단계에서 프로젝트 ID를 바꿉니다.

Valkey는 복원하지 않습니다. 매시 `feast_materialize`가 BigQuery에서 다시 채웁니다(BigQuery를 복원했거나 DAG가 다시 만든 뒤).

## 10. 팀원 서비스
- news-feed Cloud Run: **Cloud SQL이 켜지고 DB 복원이 끝난 뒤** 배포합니다.
  - 이유: 앱이 시작할 때 DB 연결 풀을 먼저 열고, 10초 안에 못 열면 종료합니다(12/18 확인: `psycopg_pool.PoolTimeout` → `Container called exit(3)`).
  - 프런트 CI가 배포합니다. 새 WIF 공급자·서비스 계정 값으로 GitHub 환경 변수를 갱신한 뒤 재배포합니다.
  - 설정 참고: 백업 `news-feed-run.yaml`(12/18 최소 인스턴스 1, 환경 변수·Secret 이름).
- logging-server Cloud Run: Terraform(`logging-server-run.tf`)과 로깅 서버 CI. 설정 참고: 백업 `logging-server-run.yaml`.
- 관심사 수집기 Job: `k8s/behavior-collector/README.md`.

## 11. DAG unpause와 한 바퀴 확인
- 12/18 백업 전에 DAG 12개를 모두 일시정지했습니다. 그 상태가 Airflow 메타 DB와 함께 사라졌으므로, 새로 설치하면 DAG 파일의 기본값으로 다시 잡힙니다 **[확인 필요: 차트 값 `dags_are_paused_at_creation`]**.
  - 12/18 이전 운영에서 `collect_naver_news_postgres`는 일부러 멈춰 두었습니다. 다시 켤지는 담당자가 정합니다.
  - 나머지 11개(`simulate_readers`, `generate_news`, `embed_articles`, `build_news_rankings`, `export_behavior_logs`, `load_raw`, `clean_events`, `build_feast_sources`, `feast_materialize`, `train_pctr`, `hello_airflow`)는 unpause합니다.
- 한 바퀴 확인: 추천순 피드 → 행동 로그 적재(5분) → 매시 적재·피처 → 매일 02:30 학습·모델 교체 → 화면 기사 출처.

## 비용 기록 (12/18)
- 프로젝트 기간(2026-10-27~12-18) 할인 전 사용액은 ₩464,409입니다.
  - 기본 크레딧(무료 체험 $300 = ₩402,977)에서 ₩320,839가 빠졌습니다.
  - 나머지는 Google 기본 할인·무료 혜택으로 상쇄됐습니다 **[추정]**.
  - 11월 인보이스는 ₩0입니다. 12월 인보이스(2027-01 초 발행)로 최종 확정합니다.
- 끄기만 한 상태(노드 0, SQL 정지)의 비용은 하루 약 $1 **[추정]**, 모두 켜 둔 상태는 하루 약 ₩14,000(12/1~13 평균)이었습니다.
