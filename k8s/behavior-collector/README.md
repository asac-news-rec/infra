# 관심사 독자 수집기 실행 환경

이슈 #99. 세호 님 수집기(frontend `scripts/logging-load`, PR #75)를 PC 대신 GKE에서 독립 Job으로 돌리기 위한 준비입니다. 목적은 처리량이 아니라 **PC 절전·종료와 상관없이 같은 독자 100명으로 수집을 이어 가는 것**입니다.

## 누가 무엇을 하나

| 항목 | 담당 | 위치 |
|---|---|---|
| 수집기 이미지 빌드·등록, digest 공유 | 주현 | Artifact Registry `news-rec/behavior-collector` |
| Secret Manager 껍데기, 값 넣기 권한, 게이트웨이 읽기 권한 | 주현 | `terraform/envs/dev/behavior-collector.tf` |
| Secret 값 넣기 | 세호 님 | Secret Manager (값을 넣는 권한은 세호 님만. 클러스터에 복사한 뒤에는 베스천 사용자 전원이 읽을 수 있음, 아래 「클러스터 접속」) |
| Namespace, ServiceAccount, PVC | 주현 | `behavior-collector.yaml` |
| 쿠버네티스 Secret 2개 (값을 화면에 띄우지 않고 옮김) | 주현 | 아래 4번 명령 |
| 상태 이전, Job 생성·재개, 결과 확인 | 세호 님 | 베스천 + `state-copy-pod.yaml` |

Job 파일은 이 저장소에 두지 않습니다. frontend `collection-job.example.yaml`에서 namespace를 `behavior-collector`로, 이미지를 아래 digest로 바꿔 세호 님이 씁니다.

## 정한 값

- namespace `behavior-collector`: Airflow와 분리합니다. 독립 Job으로 돌고(12/2 합의), 수집기 Pod가 `airflow` namespace의 DB 접속 Secret을 마운트할 수 없게 하기 위해서입니다. namespace로 줄어드는 것은 **Pod 쪽** 범위입니다. 사람의 접근 범위는 줄지 않습니다(아래 「클러스터 접속」).
- ServiceAccount `behavior-collector`: GCP 권한 없음, 쿠버네티스 API 토큰 자동 탑재 없음. 수집기는 게이트웨이 HTTPS만 부릅니다.
- PVC `behavior-collector-state`: 2Gi, `ReadWriteOnce`, `standard-rwo`(Persistent Disk). 이미지의 flock이 POSIX 디스크를 요구해서 GCS FUSE는 쓰지 않습니다.
- 쿠버네티스 Secret 이름과 키는 frontend Job 예시와 맞췄습니다: `behavior-collector-key`(`state.key`), `behavior-collector-simulator`(`token`).
- 노드: Job에 nodeSelector가 없으면 **고정 노드(fixed)**에 올라갑니다. worker 풀은 taint가 있어 올라가지 않습니다. 요청 CPU 250m, 메모리 512Mi.
  - **고정 풀을 0대로 줄이면 수집이 알림 없이 멈춥니다**(`README-platform.md` 「노드 켜기와 끄기」). 줄이기 전에 세호 님께 알리고 Job을 `suspend: true`로 멈춥니다. 상태 디스크(PVC)는 노드와 상관없이 남으므로, 노드를 다시 켠 뒤 Job을 재개하면 같은 독자로 이어집니다.
- 나가는 길: 노드가 비공개라 Cloud NAT로 게이트웨이(Cloud Run 공개 주소)에 나갑니다. NAT는 서브넷의 모든 대역(Pod 포함)을 대상으로 합니다(`nat.tf`).
- 클러스터 접속: 베스천만 됩니다. 베스천에서 친 `kubectl`은 베스천 서비스 계정(`container.developer`)으로 돌아서, Job 생성·로그 조회 권한이 따로 필요 없습니다. 그래서 사람별 쿠버네티스 권한(RBAC)은 만들지 않았습니다. 베스천 접속은 `bastion_users`에 등록된 사람만 됩니다.
  - **Secret을 읽을 수 있는 사람**: 같은 이유로 `bastion_users` 전원이 `kubectl get secret`으로 쿠버네티스 Secret 2개(상태 키, 토큰)의 값을 읽을 수 있습니다. Secret Manager 쪽은 값 넣기(`secretVersionAdder`)가 세호 님, 읽기는 게이트웨이 서비스 계정(토큰만)과 4번 명령을 실행하는 인프라 담당(`secretAccessor` 또는 Owner)입니다. 지금 팀 규모에서는 이 범위로 운영하고, 사람별로 나누려면 베스천 RBAC 후속(#95)에서 다룹니다.

## 적용 순서

### 1. 이미지 빌드·등록 [WSL]

frontend main의 PR #87 머지 커밋 `85b422e`로 빌드합니다. build context는 frontend 루트입니다.

PR #87은 수집기에 재시도와 외부 API 계측(지표)을 더한 변경입니다. PR #75(`29a8687`)와 비교하면 수집기 실행 코드는 `scripts/logging-load/`의 `collect.k6.js`, `collection-observability.mjs` 2개가 바뀌었고, 그 밖에 문서(`docs/behavior-collection/` 2개)와 테스트(`tests/` 4개)가 추가·수정됐습니다. Dockerfile·`entrypoint.sh`는 그대로입니다(12/8 `git diff --stat 29a8687 85b422e` 확인, 8개 파일).

```bash
git clone https://github.com/asac-news-rec/frontend.git ~/build-collector-85b422e && cd ~/build-collector-85b422e && git checkout --detach 85b422e17b8918e3f5338678b616f6e43ab09939
```

```bash
docker build -f scripts/logging-load/container/Dockerfile -t asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/behavior-collector:85b422e . && docker push asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/behavior-collector:85b422e && docker inspect --format '{{index .RepoDigests 0}}' asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/behavior-collector:85b422e
```

마지막 줄의 `...behavior-collector@sha256:...`가 Job과 상태 이전 Pod에 넣을 주소입니다. 태그는 덮어쓸 수 있어서 digest로 고정합니다.

현재 이미지(12/7 빌드·등록, 같은 날 세호 님께 공유):

```text
asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/behavior-collector@sha256:4086d7ac393e44cdb0b26f8d5af52c92305eab336db6f66e62c3fdffa9bd2a60
```

빌드 로그의 `exporting manifest list`, push 로그의 `85b422e: digest:`, 위 `docker inspect` 출력이 모두 같은 `sha256:4086d7ac…`인 것을 확인했습니다. 이전 이미지는 `29a8687` 태그가 붙어 있어 남습니다. 저장소 정리 규칙은 태그 없는 이미지만 7일 뒤 지웁니다(`terraform/envs/dev/registry.tf`의 `delete-old-untagged`). 되돌릴 때는 Job의 이미지를 `behavior-collector:29a8687`의 digest로 바꾸면 됩니다. 그 digest는 아래 명령으로 찾습니다([WSL] 또는 배스천, 읽기 전용).

```bash
gcloud artifacts docker images describe asia-northeast3-docker.pkg.dev/final-project-513508/news-rec/behavior-collector:29a8687 --format='value(image_summary.fully_qualified_digest)'
```

### 2. Terraform [WSL, `~/infra/terraform/envs/dev`]

`terraform.tfvars`에 `behavior_collector_secret_writers = ["<세호 님 구글 계정>"]`을 넣은 뒤 실행합니다.

```bash
terraform plan -target=google_secret_manager_secret.behavior_collector_state_key -target=google_secret_manager_secret_iam_member.behavior_collector_state_key_writer -target=google_secret_manager_secret_iam_member.behavior_collector_token_writer -target=google_secret_manager_secret_iam_member.behavior_collector_token_gateway
```

기대: 추가 4개(Secret 1, 권한 3), 변경·삭제 0.

기대와 같으면 같은 `-target`으로 적용합니다(12/3 17:07 적용 완료).

```bash
terraform apply -target=google_secret_manager_secret.behavior_collector_state_key -target=google_secret_manager_secret_iam_member.behavior_collector_state_key_writer -target=google_secret_manager_secret_iam_member.behavior_collector_token_writer -target=google_secret_manager_secret_iam_member.behavior_collector_token_gateway
```

### 3. Secret 값 넣기 [세호 님]

값은 파일에서 바로 넣고, 터미널 기록·이슈·Slack에 남기지 않습니다. 수집기는 파일을 읽을 때 앞뒤 공백·줄바꿈을 잘라서(`trim()`) 끝의 줄바꿈은 상관없습니다.

```bash
gcloud secrets versions add behavior-collector-state-key --project final-project-513508 --data-file=<키 파일 경로>
```

토큰 Secret(`behavior-collector-simulator-token`)은 게이트웨이와 같은 값이어야 합니다. 이미 값이 있으면 다시 넣지 않습니다.

### 4. 쿠버네티스에 올리기

[베스천]

```bash
kubectl apply -f ~/infra/k8s/behavior-collector/behavior-collector.yaml && kubectl -n behavior-collector get sa,pvc
```

PVC `Pending`이 정상입니다(`WaitForFirstConsumer`: 처음 마운트하는 Pod가 뜰 때 디스크가 생김).

[WSL] Secret 값을 화면에 띄우지 않고 파이프로 베스천의 `kubectl`에 넘깁니다(`helm/airflow/README.md`의 DB 접속 문자열과 같은 방식).

```bash
gcloud secrets versions access latest --secret=behavior-collector-state-key --project final-project-513508 | gcloud compute ssh news-rec-bastion --zone asia-northeast3-a --tunnel-through-iap --project final-project-513508 --command 'kubectl create secret generic behavior-collector-key -n behavior-collector --from-file=state.key=/dev/stdin'
```

```bash
gcloud secrets versions access latest --secret=behavior-collector-simulator-token --project final-project-513508 | gcloud compute ssh news-rec-bastion --zone asia-northeast3-a --tunnel-through-iap --project final-project-513508 --command 'kubectl create secret generic behavior-collector-simulator -n behavior-collector --from-file=token=/dev/stdin'
```

확인(값은 안 나오고 크기만 나옴):

```bash
kubectl -n behavior-collector describe secret behavior-collector-key behavior-collector-simulator
```

### 5. 고정 노드 여유 확인 [베스천]

```bash
kubectl describe nodes -l pool=fixed | grep -A8 "Allocated resources"
```

CPU 요청 합계에 250m, 메모리에 512Mi를 더해도 100%를 넘지 않으면 고정 노드에 올라갑니다(추가 비용 없음). 넘으면 Job이 `Pending`이 되므로 세호 님께 알리고 배치를 다시 정합니다.

### 6. 상태 이전 [세호 님, 베스천]

1. PC 수집기가 멈췄는지 확인합니다.
2. 상태 이전 Pod를 띄웁니다(이미지 주소는 1번의 digest).

```bash
IMAGE='<1번에서 나온 behavior-collector@sha256:... 주소>' && sed "s#IMAGE_WITH_DIGEST#$IMAGE#" ~/infra/k8s/behavior-collector/state-copy-pod.yaml | kubectl apply -f - && kubectl -n behavior-collector wait --for=condition=Ready pod/state-copy --timeout=5m
```

3. 베스천으로 올린 파일을 `kubectl cp`로 `/collection/inputs`, `/collection/state`, `/collection/cohort`에 옮깁니다. `writer.lock`은 옮기지 않습니다. 옮긴 뒤 Pod 안과 원본의 해시를 대조합니다.
4. 이 Pod가 처음 마운트하면서 PVC가 `Bound`가 됩니다. 디스크가 지워지지 않게 **PV 회수 정책을 Retain으로 바꿉니다**(한 번만).

```bash
PV=$(kubectl -n behavior-collector get pvc behavior-collector-state -o jsonpath='{.spec.volumeName}') && kubectl patch pv "$PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}' && kubectl get pv "$PV" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}{"\n"}'
```

기대 출력: `Retain`

5. 임시 Pod를 지웁니다. PVC는 그대로 남습니다.

```bash
kubectl -n behavior-collector delete pod state-copy
```

### 7. Job [세호 님]

frontend `server-collection.md`의 순서대로, namespace `behavior-collector`와 1번 digest로 바꾼 사본을 `suspend: true`로 만들고, 확인 조건을 다 본 뒤 재개합니다.

## 알려진 한계

- **실패 알림이 없습니다.** Job 상태와 Pod 로그를 직접 확인합니다. 모니터링 작업 때 연결합니다.
- 기존 토큰 Secret(`behavior-collector-simulator-token`)은 12/3에 gcloud로 만들어져 Terraform은 이름으로만 참조합니다(권한만 관리). Terraform으로 가져오는 것(import)은 후속입니다.
- 쿠버네티스 Secret은 Secret Manager 값을 복사한 것입니다. Secret Manager 값을 바꾸면 4번 명령을 다시 실행해야 합니다(`kubectl delete secret` 후 생성).
- 베스천 사용자는 모두 베스천 서비스 계정을 같이 써서, 클러스터 감사 로그에 사람이 아니라 베스천 계정으로 남습니다(`README-platform.md`).

## 롤백

수집을 멈출 때는 세호 님이 Job에 `suspend: true`를 적용합니다(frontend `server-collection.md`). 아래는 환경 자체를 걷어낼 때입니다.

- **상태 보존(기본)**: Job과 Pod만 지웁니다. PVC와 Secret은 남깁니다.
- **환경 삭제**: `kubectl delete -f behavior-collector.yaml`은 namespace와 PVC를 지웁니다. Retain으로 바꿨다면 디스크는 남고 PV는 `Released`가 됩니다. 디스크를 지우는 것은 세호 님이 상태가 더 필요 없다고 확인한 뒤에만 합니다.
- **Terraform**: `terraform destroy`에 2번의 `-target` 중 **게이트웨이 권한(`behavior_collector_token_gateway`)을 뺀 3개**를 붙입니다. 게이트웨이 권한까지 지우면 news-feed가 토큰을 못 읽어 수집 인증이 깨집니다. Secret을 지우면 키 값도 사라지므로 세호 님 원본 보관을 확인한 뒤에만 합니다.
