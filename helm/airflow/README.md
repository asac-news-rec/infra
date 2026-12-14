# Airflow (Helm)

이슈 #35. Airflow 공식 Helm 차트를 `airflow` 네임스페이스에 설치합니다. DAG는 GitHub 저장소 `data-ml-pipeline`의 `dags/` 폴더에서 git sync로 가져옵니다(멘토 11/12, 11/15). 조직 정책으로 deploy key를 쓸 수 없어 읽기 전용 개인 토큰(fine-grained PAT)으로 읽습니다.

## 구성 요약
- 차트 `apache-airflow/airflow` 1.22.0, Airflow 3.2.2
- 실행 방식 `LocalExecutor`, 작업 코드는 KubernetesPodOperator로 별도 파드에서 실행
- 이미지는 모두 우리 Artifact Registry 주소(`dockerhub-mirror`, `news-rec`)를 씁니다. `git-sync`는 `registry.k8s.io`에서 `news-rec`로 복사한 것입니다.
- 메타데이터 DB는 차트에 들어 있는 PostgreSQL(디스크 사용). 나중에 Cloud SQL로 바꿉니다.
- 외부 접속(GitHub 등)은 Cloud NAT(이슈 #36)가 필요합니다.

## 먼저 있어야 하는 것 (새 프로젝트에서 처음부터 만들 때 순서, PR #39 리뷰)
이 값 파일은 아래 리소스가 이미 있다고 보고 씁니다. 새 프로젝트(계정 교체)에서는 이 순서로 만듭니다.
1. Cloud NAT: `nat.tf`(PR #38, 머지됨). 없으면 git sync가 GitHub에 못 닿습니다.
2. 베스천의 Role 생성 권한: `bastion-rbac.tf`(PR #44). 없으면 `rbac.create: true` 설치가 거부됩니다.
3. GCP 서비스 계정 `airflow`와 Workload Identity 연결: `airflow-sa.tf`(PR #45, 머지됨).
4. Airflow 로그 버킷 `<프로젝트-ID>-airflow-logs`: `airflow-logs.tf`(PR #51). 없으면 원격 로그 쓰기가 실패합니다.
5. Cloud SQL Auth Proxy Service `cloud-sql-proxy.airflow.svc`: `k8s/cloud-sql-proxy/`(PR #53). 로깅 내보내기 DAG의 DB 접속 주소입니다.
6. 그다음 아래 "설치 순서", 이어서 이 문서의 날짜별 변경(이미지, Secret, env)을 적용합니다.

## 계정 교체 때 바꿀 값
프로젝트 ID `final-project-513508`이 `values.yaml`에 직접 들어 있습니다: 이미지 주소 3곳(`images.airflow`, `images.gitSync`, `postgresql.image`), 서비스 계정 주석 3곳(`scheduler`, `triggerer`, `apiServer`), 로그 버킷 주소(`config.logging.remote_base_log_folder`), env의 `GCS_BUCKET`·`GOOGLE_CLOUD_PROJECT`. 이 문서의 명령에 있는 프로젝트 ID와 `airflow-task` 주석도 함께 바꿉니다.

## 알고 쓰는 위험 (후속 이슈에서 줄임)
- **[이슈 #130 전까지] Airflow `helm upgrade`는 서명 키 유지 스크립트(post-renderer)와 함께만 실행합니다.** 차트 1.22.0은 JWT·API 서명 키를 고정 Secret으로 주지 않으면 렌더링할 때마다 새 키를 만듭니다(`randAlphaNum`). 그냥 `helm upgrade`를 하면 키가 바뀌어, 교체되는 동안 부품끼리 서명이 맞지 않아 작업이 실패합니다(12/14 09:50~09:55 내보내기 실패). 12/14에는 세호 님이 베스천에서 기존 키를 다시 쓰게 하는 `keep-airflow-signing-keys`를 `--post-renderer`로 붙여 적용했습니다. 원본은 세호 님 계정의 임시 폴더 `/tmp/asac-airflow-3fe3ee7.KcVZJs/`(재부팅하면 사라질 수 있음)에 있었고, 12/14 같은 내용(1,342바이트)을 저장소와 베스천 홈 폴더에 옮겼습니다(아래 두 줄). 32자 이상 무작위 문자열 검사(`grep -nE '[A-Za-z0-9+/=]{32,}'`)에서 걸린 줄이 없고, 내용을 읽어 키 값을 클러스터에서 읽어 오는 방식임을 확인했습니다. 고정 Secret(`jwtSecretName`, `apiSecretKeySecretName`)으로 옮기는 일은 이슈 #130(발표 후)입니다.
  - 스크립트: `helm/airflow/keep-airflow-signing-keys`(세호 님 작성, 12/14 베스천 사본을 그대로 옮김). helm이 만든 설치 내용(manifest)을 받아, 서명 키 Secret 두 개(`airflow-jwt-secret`, `airflow-api-secret-key`)의 값만 **지금 클러스터에 있는 값**으로 바꿔 끼웁니다. 키 값은 실행할 때 `kubectl get secret`으로 읽으며 파일에는 들어 있지 않습니다. 기대한 Secret이 없거나 형식이 다르면 멈춥니다(`sys.exit`). 베스천에 `python3`, PyYAML, `kubectl`이 있어야 합니다.
  - 베스천 사본: `~/airflow-post-renderer/keep-airflow-signing-keys`(12/14 14:43 장주현 계정 홈, 소유자 본인·권한 700). 다른 사람은 저장소 파일을 자기 홈에 복사해 `chmod 700`으로 씁니다.
  - 지금 쓰는 교체 명령(베스천 기본 helm v3.22.1, 12/14 확인. `<새 태그>`·`<새 digest>`는 빌드·push 출력 값으로 바꿉니다):
    ```bash
    helm upgrade airflow apache-airflow/airflow --version 1.22.0 -n airflow --reuse-values --set-string images.airflow.tag=<새 태그> --set-string images.airflow.digest=<새 digest> --post-renderer ~/airflow-post-renderer/keep-airflow-signing-keys --atomic --wait --timeout 15m
    ```
  - digest를 모르면 `--set-string images.airflow.digest=`로 비웁니다. 태그만 바꾸면 남아 있는 digest가 우선해 오류 없이 옛 이미지가 계속 돕니다.
  - 교체 뒤 확인: `kubectl get pod airflow-scheduler-0 -n airflow -o jsonpath='{.status.containerStatuses[*].imageID}'`의 sha256이 새 digest와 같은지 봅니다.
- **DB 접속 문자열이 모든 Airflow 컨테이너에 들어갑니다.** `secret` 값은 차트가 scheduler뿐 아니라 api-server, dag-processor, triggerer, 초기화 Job에도 넣습니다. 실제로 쓰는 것은 내보내기 DAG가 도는 scheduler뿐입니다. 계정 `logging_airflow`는 `behavior_logs`의 로그 읽기·내보내기 기록·오래된 로그 삭제만 할 수 있고, 클러스터 접속은 베스천으로만 되므로 지금은 받아들입니다. scheduler에만 넣는 방식(컴포넌트별 env) 또는 Secret backend는 후속 이슈에서 검토합니다.
- **scheduler, triggerer, api-server, 작업 Pod(`airflow-task`)가 같은 GCP 서비스 계정 `airflow`를 씁니다.** 그래서 화면만 보여 주는 api-server와, DAG 작성자가 띄우는 작업 Pod도 행동 로그 버킷 쓰기·삭제, BigQuery 편집, Secret 읽기 같은 권한을 똑같이 가집니다. DAG는 data-ml-pipeline main에 리뷰를 거쳐 머지된 것만 돌기 때문에 지금은 받아들입니다. 역할별로 계정을 나누는 것(api-server는 로그 버킷 읽기만)은 후속 이슈에서 검토합니다.

## 설치 순서 (베스천 안에서)
1. 노드를 켭니다(고정 노드 2개 권장). 메모리와 CPU가 모자라면 파드가 `Pending`으로 남습니다.
2. 읽기 전용 토큰을 만듭니다. 조직 정책으로 deploy key를 쓸 수 없습니다(2026-11-16 확인). GitHub → Settings → Developer settings → Fine-grained tokens → Generate new token.
   - Resource owner: `asac-news-rec`, Repository access: Only select repositories → `data-ml-pipeline`
   - Repository permissions: Contents → **Read-only** (Metadata는 자동)
   - Expiration: 60일(11/16 생성, 만료 2027-01-15). 최종 발표(12/17) 이후까지 쓰도록 잡았습니다. 만료 전에 같은 절차로 새로 만들고 Secret을 바꿉니다.
   - 조직이 승인을 요구하면 승인 요청이 가므로 승인 뒤에 사용할 수 있습니다. 토큰은 화면에 한 번만 보이니 채팅과 저장소에 올리지 않습니다.
3. 토큰이 저장소를 읽을 수 있는지 먼저 시험합니다(WSL). 토큰은 화면에 보이지 않게 입력합니다.
   ```bash
   read -rsp "토큰 붙여넣기: " T; echo
   git -c credential.helper= -c http.extraheader="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$T" | base64 -w0)" ls-remote https://github.com/asac-news-rec/data-ml-pipeline.git
   unset T
   ```
   `refs/heads/main` 같은 줄이 나오면 성공입니다. 오류(403, 404)면 토큰 권한이나 조직 승인 대기를 확인합니다.
4. 네임스페이스와 Secret을 만듭니다(베스천 안). 차트가 키 4개를 모두 참조하므로 같은 값을 4개 키로 넣습니다.
   ```bash
   kubectl create namespace airflow
   read -rsp "토큰 붙여넣기: " T; echo
   kubectl -n airflow create secret generic airflow-git-credentials --from-literal=GITSYNC_USERNAME=<GitHub-아이디> --from-literal=GITSYNC_PASSWORD="$T" --from-literal=GIT_SYNC_USERNAME=<GitHub-아이디> --from-literal=GIT_SYNC_PASSWORD="$T"
   unset T
   ```
5. 외부 접속(NAT)이 준비되었는지 확인합니다(이슈 #36).
6. 설치 전에 Secret이 생겼는지 확인합니다.
   ```bash
   kubectl -n airflow get secret airflow-git-credentials
   ```
7. 설치합니다.
   ```bash
   helm upgrade --install airflow apache-airflow/airflow --version 1.22.0 --namespace airflow -f helm/airflow/values.yaml --timeout 10m
   ```
   - 이미 설치된 클러스터에 다시 실행할 때 주의: 이슈 #130 전에는 post-renderer 없이 실행하지 않습니다(위 「알고 쓰는 위험」 첫 항목 참고).
8. 확인합니다. 파드 5개(api-server, dag-processor, postgresql, scheduler, triggerer)가 모두 `Running`이어야 합니다.
   ```bash
   kubectl -n airflow get pods
   ```

## 2026-11-16 설치 결과와 주의
- 설치 완료: 14:56 KST. 파드 5개 `Running`, 웹 화면 접속 확인(베스천 터널). git sync가 저장소를 가져오는 것을 로그로 확인했습니다.
- **권한 표(Role/RoleBinding)**: 베스천 계정에는 이를 만들 권한이 없어서 `rbac.create: false`로 설치했습니다. 설치 시 에러가 나고, 그 상태로 `helm uninstall`도 같은 이유로 실패합니다(이때는 `kubectl delete namespace airflow`로 비웁니다). 11/17에 베스천 권한을 주어(이슈 #43) `true`로 `helm upgrade`했습니다. Role 2개(`airflow-pod-launcher-role`, `airflow-pod-log-reader-role`)가 만들어지고, Airflow 서비스 계정으로 시험 파드가 만들어지는 것을 확인했습니다(13:55).
- **디스크 한도**: 서울 리전의 SSD 계열 디스크 합계 한도가 300GB(`SSD_TOTAL_GB`)입니다. 로그 디스크 기본값(스케줄러, triggerer 각 100Gi)으로는 한도를 넘어 triggerer 디스크가 만들어지지 않았습니다. 값 파일에서 5Gi로 줄였습니다. 노드 부팅 디스크(노드당 50GB), postgres 8Gi, MLflow 10Gi와 합쳐 계산합니다.
- **지울 때 디스크는 자동으로 지워지지 않습니다.** `helm uninstall` 뒤 `kubectl -n airflow delete pvc --all`을 실행해야 디스크가 해제됩니다(기록이 사라집니다).
- 기본 관리자 계정은 `admin` / `admin`입니다. 접속은 베스천 터널로만 열리지만 바꿔야 합니다(아래 "확인이 남은 것").

## 2026-11-17 변경: GCP 접근(Workload Identity, 이슈 #37)
- Terraform(`airflow-sa.tf`)이 GCP 서비스 계정 `airflow`와 Workload Identity 연결(`airflow-scheduler`, `airflow-triggerer`, `airflow-task`)을 만듭니다. `values.yaml`의 `scheduler`, `triggerer` 서비스 계정 주석이 이 연결을 씁니다.
- `airflow-task`는 KubernetesPodOperator 작업 파드 전용 서비스 계정으로, 차트가 만들지 않아 `kubectl`로 따로 만듭니다(작업에서 `service_account_name="airflow-task"`를 지정).
  ```bash
  kubectl -n airflow create serviceaccount airflow-task
  kubectl -n airflow annotate serviceaccount airflow-task iam.gke.io/gcp-service-account=airflow@<프로젝트-ID>.iam.gserviceaccount.com
  ```
- 시험(11/17 16:07): 스케줄러 파드에서 `raw-logs`의 `served/` 경로 생성·읽기·삭제 성공, 허용 밖 경로는 403.
- (12/14 이후: `helm upgrade`는 「알고 쓰는 위험」 첫 항목의 post-renderer 절차로만) **`helm upgrade`할 때 베스천의 값 파일이 오래되었을 수 있습니다.** 11/17에는 베스천의 `~/airflow-values.yaml`이 실제 설치 값과 달라 `updates to statefulset spec ... forbidden`이 났습니다. 저장소의 `helm/airflow/values.yaml`을 베스천에 복사해 쓰거나, 일부만 바꿀 때는 `--reuse-values --set <키>=<값>`으로 실제 설치된 값을 재사용합니다.

## 2026-11-17 변경: 로그를 GCS에 저장(이슈 #50)
- 작업 로그는 버킷 `final-project-513508-airflow-logs`의 `logs/` 아래에 저장됩니다(Terraform `airflow-logs.tf`, 60일 뒤 자동 삭제). `values.yaml`의 `config.logging`과 `apiServer` 서비스 계정 주석이 이 설정입니다.
- 설정은 환경 변수가 아니라 `airflow.cfg`(ConfigMap)로 들어가므로 파드에서 `env | grep AIRFLOW__LOGGING`으로 확인되지 않습니다. DAG를 실행해 GCS에 로그 파일이 생기는지 봅니다: `gcloud storage ls -r gs://final-project-513508-airflow-logs/`
- 로그 디스크(5Gi)는 작업 중 임시 파일용으로 남겨 둡니다.

## 2026-11-18 변경: 로깅 내보내기 이미지와 DB 접속 정보 (이슈 #37, #52)
세호 님의 로깅 내보내기 DAG(`export_behavior_logs.py`)는 LocalExecutor라서 스케줄러 파드 안에서 돕니다. 그래서 DAG가 쓰는 코드와 DB 접속 정보가 Airflow 이미지와 환경 변수에 있어야 합니다.
- 이미지: `docker/airflow/Dockerfile`. 기본 Airflow 3.2.2에 프런트 레포의 `services/logging-server/logging_service/`를 `/opt/logging-server/logging_service`로 복사하고, `PYTHONPATH=/opt/logging-server`, `psycopg[binary]==3.3.8`, `google-cloud-storage==3.17.1`을 설치합니다. 태그에는 프런트 커밋 SHA 앞 7자리를 적습니다(`3.2.2-logging-8bacd79`).
  ```bash
  # WSL: 프런트 레포를 해당 SHA로 받아 logging_service 폴더만 빌드 폴더에 복사한 뒤 빌드·푸시
  gh repo clone asac-news-rec/frontend frontend-src && cd frontend-src && git checkout 8bacd79cef622b67aef9cc18ee9bae7bcdfce75c && cd ..
  mkdir -p context && cp -r frontend-src/services/logging-server/logging_service context/
  docker build -f ~/infra/docker/airflow/Dockerfile -t asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/airflow:3.2.2-logging-8bacd79 context
  docker push asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/airflow:3.2.2-logging-8bacd79
  ```
- DB 접속 문자열 Secret(`logging-airflow-database-url`, 키 `LOGGING_DATABASE_URL`): 비밀번호가 화면과 베스천에 남지 않게, WSL에서 만들어 ssh 입력으로 흘려 보냅니다. 비밀번호에 `@ / : % #` 같은 문자가 있으면 접속 주소가 잘못 읽히므로 **비밀번호를 URL 인코딩(percent-encoding)해서** 넣습니다(PR #39 리뷰). 11/17에 만든 비밀번호는 `openssl rand -base64 24 | tr -d '/+=\n'`라 영문·숫자뿐이었지만, 다른 비밀번호에도 안전하게 이 방식으로 만듭니다.
  ```bash
  gcloud secrets versions access latest --secret=logging-airflow-db-password | python3 -c 'import sys, urllib.parse; pw = sys.stdin.read().rstrip("\n"); print("postgresql://logging_airflow:%s@cloud-sql-proxy.airflow.svc:5432/behavior_logs" % urllib.parse.quote(pw, safe=""), end="")' | gcloud compute ssh news-rec-bastion --zone asia-northeast3-a --tunnel-through-iap --project final-project-513508 --command 'kubectl create secret generic logging-airflow-database-url -n airflow --from-file=LOGGING_DATABASE_URL=/dev/stdin'
  ```
  비밀번호를 바꾸면 Secret을 다시 만들고(`kubectl delete secret` 후 위 명령) 스케줄러 파드를 다시 시작합니다.
- 적용: `values.yaml`의 `images.airflow`와 `secret`(차트의 `env`는 `valueFrom`을 받지 않아 `secret` 값을 씁니다). 베스천의 `~/airflow-values.yaml`이 오래되었을 수 있어 저장소의 값 파일을 복사하거나 `--reuse-values --set`을 씁니다. 11/18 11:13에는 아래로 적용했습니다(REVISION 8).
  ```bash
  helm upgrade airflow apache-airflow/airflow -n airflow --version 1.22.0 --reuse-values --set images.airflow.repository=asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/airflow --set images.airflow.tag=3.2.2-logging-8bacd79 --set-json 'secret=[{"envName":"LOGGING_DATABASE_URL","secretName":"logging-airflow-database-url","secretKey":"LOGGING_DATABASE_URL"}]' --timeout 10m --wait
  ```
  - ⚠ 기록용 명령입니다. 12/14 이후 지금 같은 교체를 할 때는 이 명령을 그대로 쓰지 말고 「알고 쓰는 위험」 첫 항목의 「지금 쓰는 교체 명령」을 씁니다(digest 갱신·비우기, 서명 키 유지 post-renderer).
- 확인(11/18 11:18): 스케줄러 파드의 이미지가 `3.2.2-logging-8bacd79`이고, 스케줄러 컨테이너에서 `psycopg.connect(os.environ["LOGGING_DATABASE_URL"])`로 접속해 `('logging_airflow', 'behavior_logs')`가 나오는 것을 확인했습니다. `airflow dags list-import-errors`는 `No data found`입니다.
- 11/24 추가: 내보내기 코드(`logging_service/interval_export.py`)가 `os.environ["GCS_BUCKET"]`, `os.environ["GOOGLE_CLOUD_PROJECT"]`를 그대로 읽는데 REVISION 8까지 두 값이 없었습니다(스케줄러 컨테이너 `env`와 `helm get values`로 확인). 비밀 값이 아니라서 `values.yaml`의 `env`로 넣고 11/24 11:25(KST)에 아래로 적용했습니다(REVISION 9). 적용 전에는 `env` 칸이 비어 있어 덮어쓴 값이 없습니다.
  ```bash
  helm upgrade airflow apache-airflow/airflow -n airflow --version 1.22.0 --reuse-values --set-json 'env=[{"name":"GCS_BUCKET","value":"final-project-513508-raw-logs"},{"name":"GOOGLE_CLOUD_PROJECT","value":"final-project-513508"}]' --timeout 10m --wait
  ```
  - ⚠ 기록용 명령입니다. 12/14 이후 지금 같은 교체를 할 때는 이 명령을 그대로 쓰지 말고 「알고 쓰는 위험」 첫 항목의 「지금 쓰는 교체 명령」을 씁니다(digest 갱신·비우기, 서명 키 유지 post-renderer).
  확인: `sts/airflow-scheduler`, `deploy/airflow-dag-processor`에서 `env | grep -E "GCS_BUCKET|GOOGLE_CLOUD_PROJECT"`로 두 줄이 나옵니다. 스케줄러는 Deployment가 아니라 StatefulSet이라 `deploy/airflow-scheduler`로는 찾을 수 없습니다. 이미 `env`에 값이 있는 상태에서 `--set-json 'env=[...]'`를 쓰면 목록 전체가 바뀌므로 기존 값을 함께 넣습니다.
- 11/25 추가: 내보내기 DAG(`export_behavior_logs.py`)는 `BEHAVIOR_EXPORT_CRON`이 없으면 자동 실행하지 않고, `catchup=True`라 `BEHAVIOR_EXPORT_START`부터 밀린 구간을 채웁니다. 세호 님 요청대로 첫 내보내기는 prune 없이 스케줄러 Pod에서 `export_interval(2026-11-24T01:00Z, 2026-11-25T01:45Z)`만 직접 실행하고(job 4개, served 120·actions 13), DB·GCS 건수와 ID 대조 뒤 11/25 15:1x(KST)에 아래로 적용했습니다(REVISION 10). 백업은 베스천 `~/airflow-values-rev9.yaml`.
  ```bash
  helm upgrade airflow apache-airflow/airflow -n airflow --version 1.22.0 --reuse-values --set-json 'env=[{"name":"GCS_BUCKET","value":"final-project-513508-raw-logs"},{"name":"GOOGLE_CLOUD_PROJECT","value":"final-project-513508"},{"name":"BEHAVIOR_EXPORT_CRON","value":"*/5 * * * *"},{"name":"BEHAVIOR_EXPORT_START","value":"2026-11-25T01:45:00Z"}]' --timeout 10m
  ```
  - ⚠ 기록용 명령입니다. 12/14 이후 지금 같은 교체를 할 때는 이 명령을 그대로 쓰지 말고 「알고 쓰는 위험」 첫 항목의 「지금 쓰는 교체 명령」을 씁니다(digest 갱신·비우기, 서명 키 유지 post-renderer).
  확인: 스케줄러·dag-processor에서 `printenv`로 네 값, `airflow dags unpause export_behavior_logs` 뒤 01:45Z부터 5분 구간이 차례로 success(16:16에 07:10Z까지 따라잡음). 각 실행의 prune은 내보냈고 받은 지 24시간 지난 기록만 지웁니다. 되돌리기는 `helm rollback airflow 9 -n airflow` 후 DAG pause(11/25 당시 기준. 이슈 #130 전에는 post-renderer 없이 실행하지 않습니다. 위 「알고 쓰는 위험」 첫 항목 참고).
- `logging_airflow`의 테이블 권한(`airflow-grants.sql`)은 FastAPI가 `behavior_logging` 스키마를 만든 뒤 관리자 계정으로 적용합니다(프런트 레포 `services/logging-server/sql/airflow-grants.sql`).

## 접속
공개 주소가 없습니다. 베스천에서 `kubectl -n airflow port-forward`로 접속합니다. 서비스 이름과 포트는 설치 후 `kubectl -n airflow get svc`로 확인합니다(**[확인 필요]**).

## 확인이 남은 것 (설치하면서 채웁니다)
- 관리자 계정 비밀번호 변경(현재 기본값 `admin`/`admin`). 설정 방법은 차트 문서로 확인
- 정적 API 비밀 키 설정(설치 출력에 "동적으로 생성된 키라 재시작이 잦을 수 있다"는 경고)
- 파드별 자원 요청과 한도(설치 후 측정), 작업 파드를 `worker` 노드 풀에 올리기 위한 toleration
- Airflow 표시 시간대(KST)
- `helm template`에서 값 이름이 무시되지 않았는지 이미지 목록으로 확인

## 롤백
```bash
helm -n airflow uninstall airflow
```
메타데이터 DB 디스크(PVC)는 남을 수 있습니다. 완전히 지울 때만 `kubectl -n airflow delete pvc --all`을 실행합니다(기록이 사라집니다).

- 11/27 추가: 세호 님 요청으로 로깅 코드를 frontend `b84398c`(#71, 내보내기 준비 잠금 범위 개선)로 올렸습니다. SQL 파일은 바뀌지 않아 DB 작업은 없고, 새 의존성 `psycopg-pool`은 로깅 서버 연결 풀 전용이라 이미지에 넣지 않았습니다(Airflow는 `interval_export` 경로만 씀). 13:19(KST) 적용(REVISION 11), 백업은 베스천 `~/airflow-values-rev10.yaml`.

  ```bash
  helm upgrade airflow apache-airflow/airflow -n airflow --version 1.22.0 --reuse-values --set images.airflow.tag=3.2.2-logging-b84398c --timeout 10m --wait
  ```
  - ⚠ 기록용 명령입니다. 12/14 이후 지금 같은 교체를 할 때는 이 명령을 그대로 쓰지 말고 「알고 쓰는 위험」 첫 항목의 「지금 쓰는 교체 명령」을 씁니다(digest 갱신·비우기, 서명 키 유지 post-renderer).

- 12/1 추가(이슈 #91, frontend #72·#73): 세호 님 로깅 병목 2차 개선 코드를 frontend `c539a07`로 올렸습니다. 새 표 `inbox_counts`(로그 건수 장부)를 트리거가 고치므로, Airflow의 오래된 로그 삭제(prune)가 막히지 않게 먼저 `logging_airflow`에 SELECT·UPDATE를 줬습니다(11:21, `sql/behavior_logs/V4__inbox_counts_grant.sql`, PR #68). 새 의존성 `psycopg-pool`은 Airflow 경로(`interval_export` → `postgres.py`)에서 불러오지 않아 이미지에 넣지 않았습니다. 이미지 digest `sha256:20853535…`, 13:14(KST) 적용(REVISION 12), 백업은 베스천 `~/airflow-values-before-c539a07.yaml`. 확인: 스케줄러 이미지 태그, `import logging_service.interval_export` ok, 교체 뒤 내보내기 13:30·13:35 success.

  ```bash
  helm upgrade airflow apache-airflow/airflow -n airflow --version 1.22.0 --reuse-values --set images.airflow.tag=3.2.2-logging-c539a07 --timeout 10m --wait
  ```
  - ⚠ 기록용 명령입니다. 12/14 이후 지금 같은 교체를 할 때는 이 명령을 그대로 쓰지 말고 「알고 쓰는 위험」 첫 항목의 「지금 쓰는 교체 명령」을 씁니다(digest 갱신·비우기, 서명 키 유지 post-renderer).

- 12/2 추가(이슈 #97, frontend #81 `5aaeeca`): 세호 님이 로깅 DB를 스키마 v2로 바꾸면서(`inbox_counts` 표·트리거 삭제, `schema_version` 2) 로깅 서버는 자동 배포됐지만 Airflow는 `c539a07` 그대로라, 옛 코드의 버전 검사(1만 허용)에 걸려 13:30(KST)부터 내보내기가 `UNSUPPORTED_POSTGRES_SCHEMA_VERSION`으로 실패했습니다. Airflow 경로(`interval_export` → `exporter`·`gcs`·`postgres`)에 새 의존성이 없어 같은 Dockerfile로 `3.2.2-logging-5aaeeca`를 빌드했습니다(digest `sha256:a3d4fc7c…6bdfb`, 빌드 뒤 이미지 안 코드가 v2인지 확인). 14:06(KST) 적용(REVISION 13), 백업은 베스천 `~/airflow-values-before-5aaeeca.yaml`. 확인: 스케줄러 이미지 태그, 교체 뒤 첫 내보내기 14:11 success, 실패 구간을 `airflow tasks clear export_behavior_logs -s 2026-12-02T04:00:00+00:00 -e <지금> --only-failed -y`로 다시 실행해 13:25~14:15 전부 success. 다시 돈 구간은 로그가 없어 `rows=0 jobs=0`(GCS 파일은 로그가 있는 구간만 생김). **되돌리기 주의**: DB가 v2라 옛 이미지(`c539a07` 이전)로 돌아가면 같은 오류가 납니다. 문제가 생기면 새 이미지를 고쳐 올립니다.

  ```bash
  helm upgrade airflow apache-airflow/airflow -n airflow --version 1.22.0 --reuse-values --set images.airflow.tag=3.2.2-logging-5aaeeca --timeout 10m --wait
  ```
  - ⚠ 기록용 명령입니다. 12/14 이후 지금 같은 교체를 할 때는 이 명령을 그대로 쓰지 말고 「알고 쓰는 위험」 첫 항목의 「지금 쓰는 교체 명령」을 씁니다(digest 갱신·비우기, 서명 키 유지 post-renderer).

- 12/14 추가(이슈 #129, frontend #98 `3fe3ee7`): 세호 님의 로깅 정리 코드로 올렸습니다. 내보내기 DAG가 GCS에 올린 기록의 원본 JSON(`canonical_json`)을 빈 값으로 비워, 로깅 서버의 수집 상한(원본 JSON이 남은 10만 건)에 걸리지 않게 합니다.
  - 순서: ① DB 권한 V5(`sql/behavior_logs/V5__canonical_json_update_grant.sql`, 09:48:58 KST 재적용, 장주현) → ② 이미지 빌드·푸시(장주현, 같은 Dockerfile, digest `sha256:b1f0dbf20cf431f71f23fbeb51465311bcbf0a6dfec82d82d88ec95972f4b5a0`) → ③ Helm 적용(세호 님, 베스천).
  - 09:54:16 첫 시도는 새 API 서버가 시작 점검 시간(차트 기본 10초 x 6회) 안에 준비되지 못해 `--atomic`으로 자동 롤백됐습니다. 이 교체 중 서명 키가 바뀌어 09:50~09:55 내보내기가 실패했고, 다시 실행해 성공했습니다.
  - 10:04:49 기존 서명 키를 유지하는 post-renderer를 붙여 다시 시도, 10:16:30 이미지 교체 완료(REVISION 17). 이어서 API 서버 `startupProbe.failureThreshold`를 6 → 18로 늘려 10:18:40 반영(REVISION 18). 이 두 값이 이 PR의 `values.yaml`입니다.
  - Helm 이력(`helm history`, UTC → KST): REVISION 15 첫 시도(실패) → 16 10:02:23 「Rollback to 14」(자동 롤백) → 17 10:04:51 시작·10:16:30 완료 → 18 10:16:46 시작·10:18:40 완료(deployed).
  - 운영 값 대조(12/14 14:41, 장주현, `helm get values airflow -n airflow`): `tag: 3.2.2-logging-3fe3ee7`, `digest: sha256:b1f0dbf2…4b5a0`, apiServer `failureThreshold: 18`이 이 저장소 `values.yaml`과 같습니다(같이 나온 `tag: v4.4.2`는 git-sync 이미지, `failureThreshold` 5·30은 스케줄러 livenessProbe·startupProbe로 저장소 값과 같음).
  - 확인(세호 님): 원본 JSON이 남은 줄 4,336건(09:51~09:52, 노출 2,100 + 행동 2,236) → 276건. 10:21:08 기준 비운 줄은 10,207건(노출 5,020 + 행동 5,187, 교체 중 새로 들어온 로그 포함). 표본 30건이 DB와 GCS에 같은 이벤트 ID로 있고 GCS 파일 SHA-256이 DB 기록과 일치.
  - 되돌리기: 이미지를 `3.2.2-logging-5aaeeca`로 되돌린 뒤(「알고 쓰는 위험」 첫 항목의 지금 쓰는 교체 명령에서 태그를 `3.2.2-logging-5aaeeca`로 바꾸고 digest는 `--set-string images.airflow.digest=`로 비웁니다. `helm rollback`은 예전 리비전에 저장된 서명 키를 다시 쓰므로 지금 키와 달라질 수 있어 이슈 #130 전에는 쓰지 않습니다) DB 권한 V5를 REVOKE합니다(순서는 `sql/behavior_logs/README.md`). 이미 비운 원본 JSON은 되돌아오지 않고 GCS에 있습니다.

  ```bash
  # 베스천 /tmp/asac-airflow-3fe3ee7.KcVZJs 에서 실행(세호 님 기록)
  # 10:04:49~10:16:30 이미지 교체 (REVISION 17)
  ./linux-amd64/helm upgrade airflow ./airflow-1.22.0.tgz -n airflow --reuse-values --set-string images.airflow.tag=3.2.2-logging-3fe3ee7 --set-string images.airflow.digest=sha256:b1f0dbf20cf431f71f23fbeb51465311bcbf0a6dfec82d82d88ec95972f4b5a0 --post-renderer ./keep-airflow-signing-keys --atomic --wait --timeout 15m
  # 10:16:44~10:18:40 시작 점검 설정 반영 (REVISION 18)
  ./linux-amd64/helm upgrade airflow ./airflow-1.22.0.tgz -n airflow --reuse-values --set apiServer.startupProbe.failureThreshold=18 --post-renderer ./keep-airflow-signing-keys --no-hooks --atomic --wait --timeout 8m
  ```

## 2026-12-09 변경: Airflow 상주 부품 자원 예약과 스케줄러 HTTP 점검 (이슈 #115)

- 현상: 12/8 13:04~13:11(KST) 스케줄러가 4번 재시작해 실행 중 작업이 끊겼습니다(LocalExecutor라 스케줄러와 함께 종료). 12/9 13:47 기준 3일간 재시작 scheduler 89회, dag-processor 45회, triggerer 38회.
- 근본 원인: 고정 노드 2대(e2-standard-2)에 **상주 서비스**(Airflow·Valkey·MLflow·추론 서버)와 **매시 배치 작업 파드**(embed_articles 500m·2Gi, materialize_feast 500m·2Gi 등)가 함께 올라갑니다. Airflow 부품은 requests가 없어(BestEffort) 쿠버네티스가 0으로 보고 한 노드에 몰았고, 같은 노드에 배치 작업까지 오르면 CPU 100%를 넘겨 점검 CLI(`airflow jobs check`, 약 11초)가 20초 제한을 넘깁니다.
  - 12/9 실측: 노드 3qku 사용 103%(scheduler 382m, dag-processor 최대 352m, triggerer 최대 292m, embed-articles 최대 790m가 모두 이 노드), 노드 olb1 사용 16%.
  - 예약(requests) 합계는 반대로 3qku 71%, olb1 98%였습니다(`kubectl describe nodes`는 이름순으로 출력). 예약과 실제 사용이 어긋나 있어 쿠버네티스가 바쁜 노드를 한가하다고 판단합니다.
- 해결(두 저장소, 순서 중요):
  1. **data-ml-pipeline**: 매시 작업 파드를 worker 풀로 보냅니다(`node_selector={"pool": "worker"}`와 `workload=worker` toleration, train_pctr와 같은 방식). worker 풀은 원래 작업용으로 만든 자동 증감 풀(0~2대)입니다(`terraform/envs/dev/gke-nodepools.tf`).
  2. **이 저장소(values.yaml)**: 상주 Airflow 부품 4개에 실측 기반 requests(합계 CPU 750m·메모리 3Gi)와 메모리 limit을 주고, 스케줄러 점검을 내장 HTTP 점검(`127.0.0.1:8974/health`, `config.scheduler.enable_health_check`)으로 바꿉니다. 점검 서버는 `127.0.0.1`에서만 받고(`scheduler_health_check_server_host`) Service·Ingress로 열지 않습니다. dag-processor·triggerer는 차트 기본 CLI 점검을 유지하되 제한을 20초 → 30초로 늘립니다.
  - 순서: 1을 먼저 적용해 고정 노드의 배치 작업 예약(최대 약 CPU 1.5코어·메모리 5Gi)을 비운 뒤 2를 적용합니다. 2만 먼저 올리면 고정 노드 CPU 예약 여유(12/9 약 600m)가 750m보다 작아 Airflow 파드가 Pending이 될 수 있습니다.
  - 태원 님 초안(scheduler 500m·2Gi만)은 쓰지 않았습니다. 12/9 기준 CPU 500m은 한 노드에만, 메모리 2Gi는 다른 노드에만 들어가 함께 받아 줄 노드가 없었고, 다른 부품(dag-processor·triggerer)의 재시작도 남습니다.
- 적용 순서(베스천):
  1. 백업: `helm get values airflow -n airflow > ~/airflow-values-before-115.yaml`, `helm history airflow -n airflow`(직전 REVISION 기록), `airflow dags list` 결과 저장(활성 DAG 목록).
  1-1. 값 비교: 지금까지는 `--reuse-values --set`으로 적용했고 이번에는 `-f values.yaml`로 덮어씁니다. 설치본에만 있는 값이 조용히 사라지지 않게 `diff <(yq -P 'sort_keys(..)' ~/airflow-values-before-115.yaml) <(yq -P 'sort_keys(..)' ~/values-115.yaml)(값 파일은 3-1 방법으로 옮겨 둡니다)`로 이번에 바꾼 키(resources, probe, `config.scheduler`)만 다른지 확인합니다. `yq`가 없으면 `helm upgrade ... --dry-run` 렌더링을 비교합니다.
  2. 여유 확인: data-ml-pipeline 변경 후 `kubectl describe nodes | grep -A8 "Allocated resources"`에서 두 노드 CPU 예약 여유 합계가 750m 이상이고, scheduler(400m·1.5Gi)가 들어갈 노드가 있는지 확인합니다.
  3. 활성 DAG 일시정지 → 실행·대기 중 작업 종료 확인. 정시와 02:30(학습)을 피합니다. 내보내기 DAG(5분 주기)도 멈춥니다.
  3-1. 값 파일 옮기기: 베스천에는 git이 없습니다(12/9 `git: command not found` 확인). 저장소의 `helm/airflow/values.yaml`을 베스천 `~/values-115.yaml`로 옮깁니다. 방법은 둘 중 하나입니다.
     - 붙여 넣기: 베스천에서 `cat > ~/values-115.yaml <<'EOF_VALUES'`를 입력하고, 파일 내용을 붙여 넣은 뒤 `EOF_VALUES`로 닫습니다. `wc -l`로 줄 수가 저장소 파일과 같은지 확인합니다.
     - 복사: 저장소가 있는 PC에서 `gcloud compute scp helm/airflow/values.yaml news-rec-bastion:~/values-115.yaml --zone asia-northeast3-a --tunnel-through-iap`를 실행합니다.
     - 옮긴 뒤 리허설: `helm template airflow apache-airflow/airflow --version 1.22.0 -n airflow -f ~/values-115.yaml | grep -n -A6 "livenessProbe:\|requests:"`로 4개 부품의 `requests`와 스케줄러 probe의 `curl ... 8974/health`가 보이는지 확인합니다(클러스터는 바뀌지 않음).
  4. `helm upgrade airflow apache-airflow/airflow --version 1.22.0 -n airflow -f ~/values-115.yaml --timeout 10m`(3-1에서 옮긴 저장소 값 파일 기준. 이슈 #130 전에는 post-renderer 없이 실행하지 않습니다. 위 「알고 쓰는 위험」 첫 항목 참고).
  5. 확인: `kubectl get pods -n airflow -o wide`에서 네 부품 Running·Ready이고 두 노드에 나뉘었는지, `kubectl describe pod airflow-scheduler-0 -n airflow`에 probe 실패 이벤트가 없고 QoS가 `Burstable`인지.
  5-1. 메모리 확인: `kubectl describe pod airflow-scheduler-0 -n airflow`의 `Last State: Terminated` / `Reason: OOMKilled`가 없어야 합니다. 정각 배치 시간대에 `kubectl top pods -n airflow --containers`로 scheduler 최댓값을 다시 재서 requests·limit이 맞는지 봅니다(12/9 1394Mi는 14:03 측정값으로 최댓값 확인 전).
  6. 백업한 목록의 DAG만 다시 활성화하고, 다음 정시 구간에서 재시작 수가 늘지 않는지(`RESTARTS`), 매시 DAG가 성공하는지, 작업 파드가 worker 노드에 뜨는지 확인합니다.
- 되돌리기: `helm rollback airflow <1번에서 기록한 REVISION> -n airflow` 후 DAG 상태 확인. 12/14 이후에는 `helm rollback`을 쓰지 않습니다(이슈 #130 전에는 post-renderer 없이 실행하지 않습니다. 위 「알고 쓰는 위험」 첫 항목 참고). 값 파일만 바뀌어 DB·이미지 변경은 없습니다.
- 비용: 고정 노드는 그대로입니다. worker 노드가 매시 작업 동안 켜집니다(작업 시간 + 유휴 약 10분 뒤 축소). 하루 약 12시간 켜진다고 보면 e2-standard-2 1대 반나절분, 하루 약 1달러 안팎입니다 [추정, 적용 후 결제 화면으로 확인]. 12/12부터 worker 노드는 `e2-highmem-2`(이슈 #127)라 약 1.35배입니다 [추정].
- 받아들인 설계 대가: LocalExecutor라 스케줄러가 재시작하면 실행 중 작업이 끊기는 구조는 그대로입니다. 이번 변경은 재시작 원인(자원 부족)을 없애는 것이고, 실행기 교체(KubernetesExecutor)는 구조 변경이라 이번 범위에 넣지 않았습니다.
- 적용 결과: (적용 후 기록)
