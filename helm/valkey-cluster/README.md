# Valkey 클러스터 모드 (Helm)

이슈 #104. Feast 피처를 담는 Valkey를 단독(standalone) 1개에서 클러스터 모드로 바꾼다. 목적은 Pod 1개나 노드 1대가 내려가도 피처가 남아 있게 하는 것이다. 설정은 `values.yaml`에 있다.

**[계획]** 아직 설치하지 않았다. 지금 운영 중인 것은 단독 구성(`helm/valkey`)이다.

## 왜 바꾸나

- 지금 단독 구성은 디스크가 없어 Pod가 다시 뜨면 메모리가 빈다. 12/6 GKE 자동 업그레이드로 노드가 교체되며 키가 28,216개에서 517개로 줄었고, 그 사이 추론 서버는 빈 피처로 점수를 냈다.
- 멘토님 지시: 클러스터 모드 3노드(11/16·11/19), 운영 중 샤드 실험(11/29), 지표 → 메모리 알림 → 클러스터 실험 순서(12/1).

## 구성

| 항목 | 값 | 이유 |
|---|---|---|
| 차트 | `bitnami/valkey-cluster` 3.0.25 (`oci://registry-1.docker.io/bitnamicharts/valkey-cluster`) | 지금 쓰는 공식 차트(`valkey/valkey`)는 단독·복제·Sentinel만 있고 클러스터 모드가 없다(12/7 확인) |
| 이미지 | `bitnamilegacy/valkey-cluster:8.1.3-debian-12-r3`을 `dockerhub-mirror`로 받음 | 차트 기본 `bitnami/valkey-cluster` 태그는 Docker Hub에서 404(12/7 확인). 비공개 노드는 복사본 저장소로 받는다 |
| 위치 | 네임스페이스 `valkey-cluster`, 릴리스 이름 `valkey-cluster` | 전환이 끝날 때까지 기존 `valkey`와 나란히 둔다 |
| 형태 | Pod 6개(primary 3 + 조각마다 replica 1), StatefulSet | 데이터를 3조각으로 나누고, 조각마다 복사본을 둔다 |
| 접속 주소 | `valkey-cluster.valkey-cluster.svc.cluster.local:6379` [설치 후 확인] | 클러스터 클라이언트가 처음 붙는 주소. 이후 조각 위치는 클라이언트가 Valkey에서 받아 Pod로 직접 붙는다 |
| 디스크 | Pod마다 1Gi(`standard-rwo`), AOF 켬 | 고정 노드 2대라 primary와 replica가 같이 내려갈 수 있어 디스크로 지킨다 |
| 메모리 | 조각당 `maxmemory 100mb`, `volatile-ttl` | 12/7 실측 21.35MB를 3조각으로 나누면 조각당 약 7MB |
| 리소스 | Pod마다 requests CPU 50m·메모리 128Mi, limits 메모리 256Mi(6개 합계 CPU 300m·메모리 768Mi) | 고정 노드 예약률(12/7): 노드1 CPU 46%, 노드2 CPU 85% |
| 인증 | 비밀번호 켬, Secret `valkey-cluster-auth`(키 `valkey-password`) | 단독 구성은 인증이 없어 클러스터 안 모든 Pod가 `FLUSHALL`까지 할 수 있었다 |
| 접속 허용 | NetworkPolicy: `airflow`, `inference` 네임스페이스만 6379 허용 | Feast materialize 작업 Pod와 추론 서버만 쓴다 |
| PDB | 차트 기본 생성 | 노드 비우기 때 한 번에 여러 Pod가 빠지지 않게 |
| 지표 | 끔 | Prometheus 설치 이슈에서 켠다(지금 켜면 수집할 곳 없이 Pod 6개에 수집기만 붙는다) |

### 왜 6개인가

데이터를 3칸(primary)에 나눠 담고, 칸마다 예비본(replica)을 하나씩 둔다. primary 하나가 죽으면 남은 primary들이 과반수로 "그 예비본을 primary로 올리자"를 정한다. primary가 2개면 1개가 죽었을 때 남은 1개는 절반이라 정할 수 없고, 3개면 남은 2개가 과반이다. 그래서 클러스터 모드는 primary를 최소 3개 요구한다(차트도 3개 미만이면 생성에 실패한다).

## 한계 (노드 2대)

- Pod 6개가 고정 노드 2대에 3개씩 놓인다. 노드 1대가 업그레이드로 내려가면 primary 2개가 같이 빠질 수 있고, 그러면 남은 primary 1개는 과반이 아니라 replica 승격을 정하지 못한다. 노드가 돌아올 때까지 클러스터가 `cluster_state:fail`이 될 수 있다.
- 데이터는 디스크(AOF)로 남으므로 Pod가 다시 뜨면 읽어 온다. 멈춘 동안 추론 서버가 어떻게 응답하는지는 윤모 님께 확인한다 [미확인].
- 노드 3대면 이 문제가 줄지만 노드 비용이 늘어난다. 멘토님께 보고하고 결정한다 [미정].

## 설치 [계획, 배스천]

### 0. 설치 전 확인

차트 값과 이미지 목록을 먼저 본다. 이미지가 전부 `asia-northeast3-docker.pkg.dev/.../dockerhub-mirror/bitnamilegacy/...`여야 한다.

```bash
helm template valkey-cluster oci://registry-1.docker.io/bitnamicharts/valkey-cluster --version 3.0.25 -n valkey-cluster -f ~/infra/helm/valkey-cluster/values.yaml | grep -n "image:"
```

뜻: 설치하지 않고 만들어질 쿠버네티스 파일만 출력해 이미지 주소를 확인한다(읽기 전용).

### 1. 네임스페이스와 비밀번호 Secret

```bash
kubectl create namespace valkey-cluster
```

```bash
kubectl -n valkey-cluster create secret generic valkey-cluster-auth --from-literal=valkey-password="$(openssl rand -base64 24 | tr -d '/+=')"
```

뜻: 무작위 비밀번호를 만들어 화면에 띄우지 않고 Secret에 바로 넣는다. Feast·추론 서버도 이 값을 써야 하므로 같은 값을 `airflow`·`inference` 네임스페이스에 옮기는 방법은 윤모 님과 정한다 [미정].

### 2. 설치

```bash
helm install valkey-cluster oci://registry-1.docker.io/bitnamicharts/valkey-cluster --version 3.0.25 -n valkey-cluster -f ~/infra/helm/valkey-cluster/values.yaml
```

### 3. 확인

```bash
kubectl -n valkey-cluster get pods -o wide
```

기대: `valkey-cluster-0`~`5` 6개가 Running, NODE 열에 노드 2대가 섞여 있다.

```bash
kubectl -n valkey-cluster exec valkey-cluster-0 -- sh -c 'valkey-cli -a "$(cat $VALKEY_PASSWORD_FILE)" --no-auth-warning cluster info' | grep -E "cluster_state|cluster_size|cluster_known_nodes"
```

기대: `cluster_state:ok`, `cluster_size:3`, `cluster_known_nodes:6`. 환경변수 이름 `VALKEY_PASSWORD_FILE`은 차트의 비밀번호 파일 방식(`usePasswordFiles: true`) 기준이다 [설치 후 확인: `kubectl -n valkey-cluster exec valkey-cluster-0 -- env | grep PASSWORD`].

## 전환 순서 [계획]

1. 위 설치·확인(기존 `valkey`는 그대로).
2. 윤모 님: Feast `redis_type: redis_cluster`와 접속 주소·비밀번호, 추론 서버를 클러스터 클라이언트로 변경(data-ml-pipeline `feature_store.gcp.yaml`, `serving/recommend.py`).
3. 전체 materialize(`feast_full_materialize=true`, 끝나면 `false`) → 키 수 확인(단독 기준 약 28,216개). 클러스터는 조각마다 키를 나눠 가지므로 primary 3개의 `dbsize`를 더한다.
4. 추론 서버 `/readyz` 확인.
5. 실험: primary 1개 삭제 → replica 승격, 키 수 유지, 추론 응답 유지. 노드 재시작 → 디스크에서 복구. 결과는 PR에 기록.
6. 기존 단독 Valkey 삭제(`helm -n valkey uninstall valkey`)와 `helm/valkey` 문서 정리.

## 롤백

- 6단계 전: Feast 설정과 추론 서버를 이전 주소(`valkey.valkey.svc.cluster.local:6379`, 인증 없음)로 되돌린다. 새 릴리스는 `helm -n valkey-cluster uninstall valkey-cluster`로 지운다. 디스크(PVC)는 남으므로 `kubectl -n valkey-cluster delete pvc -l app.kubernetes.io/instance=valkey-cluster`로 따로 지운다.
- 6단계 후: `helm/valkey`로 단독 구성을 다시 설치하고 전체 materialize로 다시 채운다.

## 비용 [추정]

- CPU·메모리: 고정 노드에 들어가면 추가 노드 비용은 없다(Standard 클러스터는 노드 단위 과금). 노드2는 85%라 3개(CPU 150m)가 가면 빠듯하고, 안 들어가면 노드1에 몰리거나 Pending이 된다.
- 디스크: 1Gi × 6 = 6Gi 영구 디스크. 단가는 가격표로 확인해 PR에 적는다.

## 위험

- `bitnamilegacy` 이미지는 2025-08-08 이후 갱신되지 않는다(보안 패치 없음). 학습용으로 쓰고, 오래 쓸 경우 다른 이미지로 바꾼다.
- 차트도 `bitnamicharts` OCI에서 받는다. 이 저장소가 바뀌거나 막히면 설치·업그레이드가 안 된다.
