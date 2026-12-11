# Valkey (Helm)

GKE 클러스터 안에서 쓰는 캐시용 Valkey를 공식 Helm 차트로 설치한다. 설정은 `values.yaml`에 있다.

## 구성

| 항목 | 값 |
|---|---|
| 차트 | `valkey/valkey` 0.12.1(앱 9.1.3), 저장소 `https://valkey.io/valkey-helm/` |
| 위치 | 클러스터 `news-rec-gke`, 네임스페이스 `valkey`, 릴리스 이름 `valkey` |
| 형태 | 단독(standalone) 1개, Deployment(교체 방식 `Recreate`, 이슈 #113) |
| 클러스터 | 비공개 Standard 클러스터(11/16 재구성). 11/5 첫 설치는 Autopilot이었다 |
| 접속 주소 | `valkey.valkey.svc.cluster.local:6379` (다른 네임스페이스에서는 이 전체 이름을 쓴다. `valkey`만 쓰면 `valkey` 네임스페이스 안에서만 찾아진다) |
| 디스크 | PVC 1Gi(`standard-rwo`) + AOF(`appendonly yes`), 이슈 #113. 재시작해도 데이터가 남는다. 12/8 이전 운영은 디스크 없음 |
| 인증 | 없음(`auth.enabled: false`). ClusterIP라 클러스터 밖에서는 접근할 수 없지만, 클러스터 안의 모든 파드는 접근할 수 있다 |
| 리소스 | CPU 250m, 메모리 512Mi |
| 비용 | Standard 클러스터는 파드 요청량이 아니라 노드(VM) 단위로 과금된다. Valkey는 기존 노드에 들어가 있어 Valkey 때문에 늘어나는 비용은 없다(노드가 부족해 노드를 늘리면 그 노드 비용이 생긴다) |

## 현재 운영 값과 주의 (2026-12-06 확인)

`values.yaml`과 지금 클러스터에 적용된 값이 다르다. 이슈 #113(디스크 저장 켜기)에서 이 파일로 업그레이드하면 아래 값도 함께 바뀐다.

| 항목 | 운영 중(`helm get values`, `CONFIG GET`) | `values.yaml` |
|---|---|---|
| `maxmemory` | `0`(상한 없음) | `400mb` |
| `maxmemory-policy` | `noeviction`(가득 차면 쓰기 거부) | `volatile-ttl`(TTL 있는 키부터 삭제) |

- 이슈 #113 업그레이드 때 디스크·`appendonly`·`Recreate`와 함께 메모리 상한(`400mb`, `volatile-ttl`)도 적용된다. 12/7 사용량은 약 21MB라 상한에 걸리지 않는다.
- 디스크를 처음 켜는 업그레이드는 빈 디스크로 시작하므로 피처가 한 번 빈다. 바로 "재시작한 뒤 다시 채우기"를 한다.
- 노드 교체(GKE 자동 업그레이드 등)로 파드가 옮겨져도 같은 일이 생긴다. 12/6에 실제로 일어났다(키 28,216개 → 517개).

값 이름 주의: 이 차트 버전(0.12.1)에서 단독 구성의 디스크 설정은 `dataStorage`이다. `persistence`는 복제(replica) 전용(`replica.persistence`)이라서 단독 구성에 적으면 오류 없이 무시된다.

## 설치 (배스천에서)

배스천 접속자는 sudo가 없어서 helm을 홈 디렉터리에 설치한다. WSL에는 helm이 없다.

```bash
# 레포(WSL)에서 values 파일을 배스천으로 복사
gcloud compute scp helm/valkey/values.yaml news-rec-bastion:~/values.yaml --zone <존> --tunnel-through-iap --project <프로젝트-ID>

# 배스천에서 helm 설치(홈 디렉터리). 스크립트와 helm 버전을 태그로 고정한다.
curl -fsSL -o get_helm.sh https://raw.githubusercontent.com/helm/helm/v3.22.1/scripts/get-helm-3
mkdir -p ~/bin
USE_SUDO=false HELM_INSTALL_DIR=$HOME/bin DESIRED_VERSION=v3.22.1 bash get_helm.sh
export PATH=$HOME/bin:$PATH

# 차트 저장소 추가와 설치
helm repo add valkey https://valkey.io/valkey-helm/
helm repo update
helm install valkey valkey/valkey --version 0.12.1 -n valkey --create-namespace -f ~/values.yaml
```

설치 전에 `helm show values valkey/valkey --version 0.12.1`로 키 이름을 확인한다. Helm은 모르는 키를 오류 없이 무시하므로, 설치 후 `helm get values valkey -n valkey`로 적용된 값도 확인한다.

## 확인 결과 (2026-11-05, 당시 Autopilot 클러스터)

| 확인 | 결과 |
|---|---|
| `helm list -n valkey` | `valkey-0.12.1`, 앱 9.1.3, STATUS `deployed`, REVISION 1 |
| 파드 | `valkey-6b966c6bf-dj758` 1/1 Running |
| 파드 안 접속 | `kubectl exec -n valkey deploy/valkey -- valkey-cli ping` → `PONG` |
| 서비스 경유 접속 | 임시 파드에서 `valkey-cli -h valkey -p 6379 ping` → `PONG`(임시 파드는 삭제됨) |
| 적용된 값 | `helm get values`에 `auth.enabled: false`, `dataStorage.enabled: false`, 리소스 250m/512Mi |
| 메인 컨테이너 요청값 | CPU 250m, 메모리 512Mi |
| 초기화 컨테이너 요청값 | Autopilot이 CPU 250m, 메모리 512Mi, 임시 저장소 1Gi로 채움 |
| 디스크를 켰을 때 | `dataStorage.enabled=true`, `requestedSize=5Gi`로 렌더링하면 PVC가 생성됨(클러스터에는 적용하지 않음) |

## 한계와 후속 작업

- 단독 파드 1개이고 PDB(중단 허용 개수 설정)가 없다. 디스크(이슈 #113)로 재시작 뒤 데이터는 남지만, 재시작하는 동안(수십 초)은 접속이 끊긴다. 끊기지 않게 하는 것은 이슈 #104(클러스터 모드: primary 3개 + replica)에서 한다.
- 피처가 비었을 때 추론 서버 동작은 두 경우로 나뉜다. 복구는 어느 경우든 아래 "재시작한 뒤 다시 채우기"를 따른다.
  - 연결은 되지만 피처가 비어 있음(12/6 실제 사례): 오류 없이 빈 피처로 점수를 낸다. 겉으로는 정상이라 `valkey-cli dbsize`로 키 수를 봐야 알 수 있다.
  - Valkey 연결 실패·지연: 인기순 fallback으로 대체한다(11/16 PR 코멘트에 적힌 동작). 실측 확인은 이슈 #104 Pod 삭제 실험에서 한다.
- 인증과 네트워크 정책(NetworkPolicy)이 없어 클러스터 안의 모든 파드가 `FLUSHALL`, `CONFIG SET`까지 할 수 있다. 이슈 #104에서 새 클러스터를 설치할 때 인증과 NetworkPolicy를 함께 다룬다.
- 차트 버전을 올릴 때는 `helm show values`로 키가 바뀌었는지 확인한다.

## 바꾸기와 삭제

values를 바꿀 때의 절차다. 02:30 학습·매시 정각 materialize와 겹치지 않는 시간에 한다.

```bash
# 1) 레포(WSL)에서 수정한 values를 배스천으로 다시 복사한다. 빠뜨리면 레포와 클러스터 값이 어긋난다
gcloud compute scp helm/valkey/values.yaml news-rec-bastion:~/values.yaml --zone <존> --tunnel-through-iap --project <프로젝트-ID>

# 2) 배스천에서 먼저 API 서버 검증만 한다(실제 변경 없음, Helm 3.13 이상). 교체 방식 변경 같은 거부(Forbidden)를 미리 잡는다
helm upgrade valkey valkey/valkey --version 0.12.1 -n valkey -f ~/values.yaml --dry-run=server

# 3) 배스천에서 반영한다(Recreate라 옛 파드가 먼저 내려가고 수십 초 접속이 끊긴다. 디스크가 있으면 데이터는 남는다)
helm upgrade valkey valkey/valkey --version 0.12.1 -n valkey -f ~/values.yaml

# 4) 적용된 값이 레포의 values.yaml과 같은지 확인한다
helm get values valkey -n valkey

# 되돌리기(<이전 REVISION>은 helm history valkey -n valkey로 확인)
helm rollback valkey <이전 REVISION> -n valkey
```

레포 값과 클러스터 값이 같은지는 지금은 사람이 2)~4) 단계를 지켜서 맞춘다(Argo CD 같은 자동 동기화는 아직 없다).

## 디스크 저장 켜기 (이슈 #113)

처음 켤 때의 실행 순서다. 기록·검증을 먼저 하고 마지막에 반영한다(단독 Pod라 업그레이드하는 순간 교체되므로, 그 전에 잴 것은 먼저 잰다). 02:30 학습·매시 정각 materialize와 겹치지 않게 매시 20~40분 사이에 한다.

```bash
# 1) [배스천] 적용 전 키 수 기록. 업그레이드 뒤에는 옛 Pod가 없어 다시 잴 수 없다
kubectl exec -n valkey deploy/valkey -- valkey-cli dbsize

# 2) [배스천] 지금 REVISION 기록. 되돌릴 때 이 번호로 돌아간다
helm history valkey -n valkey

# 3) [WSL] 레포 values를 배스천으로 복사
gcloud compute scp helm/valkey/values.yaml news-rec-bastion:~/values.yaml --zone <존> --tunnel-through-iap --project <프로젝트-ID>

# 4) [배스천] 렌더링 확인(클러스터 변경 없음). PVC에 helm.sh/resource-policy: keep이 붙고, strategy가 Recreate인지 본다
helm template valkey valkey/valkey --version 0.12.1 -n valkey -f ~/values.yaml | grep -n -E "kind: PersistentVolumeClaim|resource-policy|type: Recreate|appendonly"

# 5) [배스천] 서버 측 dry-run(클러스터 변경 없음, Helm 3.13 이상). RollingUpdate→Recreate 변경이 거부(Forbidden)되지 않는지 본다
helm upgrade valkey valkey/valkey --version 0.12.1 -n valkey -f ~/values.yaml --dry-run=server

# 6) [배스천] 반영. Recreate라 옛 Pod가 먼저 내려가고 수십 초 접속이 끊긴다
helm upgrade valkey valkey/valkey --version 0.12.1 -n valkey -f ~/values.yaml

# 7) [배스천] PVC가 Bound인지, AOF가 켜졌는지, 적용 값이 레포와 같은지
kubectl get pvc -n valkey
kubectl exec -n valkey deploy/valkey -- valkey-cli config get appendonly
helm get values valkey -n valkey
```

8. 빈 디스크로 시작했으므로 "재시작한 뒤 다시 채우기"로 전체 materialize를 하고, `dbsize`가 1)의 값과 비슷해졌는지 본다. 이 사이 추론 서버는 연결은 되지만 피처가 빈 상태다("한계와 후속 작업" 첫째 경우).
9. 재시작 실험: `kubectl delete pod -n valkey -l app.kubernetes.io/name=valkey` 후 새 파드에서 `dbsize`가 그대로인지 본다.
10. 되돌리기: `helm rollback valkey <2)에서 기록한 REVISION> -n valkey`(디스크 없는 이전 값으로 돌아가며 파드가 재시작된다) → 전체 materialize. `keepPvc: true`라서 PVC(`valkey`)와 AOF는 rollback 뒤에도 남는다. 다시 디스크를 켜면 그대로 붙어 복구에 쓸 수 있고, 더 쓰지 않을 때만 `kubectl delete pvc -n valkey valkey`로 직접 지운다.

비용: `standard-rwo`(pd-balanced) 1Gi 디스크 1개. GB당 월 약 $0.1대라 한 달 수백 원 수준이다(서울 리전 정확한 단가는 가격 계산기로 확인). 디스크는 노드를 0개로 줄여도, PVC를 지우기 전까지 계속 과금된다. 노드 비용은 그대로다.

## 재시작한 뒤 다시 채우기

1. 키 수 확인: `kubectl exec -n valkey deploy/valkey -- valkey-cli dbsize`
2. Airflow에서 Feast 전체 materialize를 실행한다(Variable `feast_full_materialize=true` → 완료 후 `false`로 되돌림).
3. 다시 키 수를 확인한다(12/7 기준 약 28,216개).

삭제는 배스천에서 한다(차트 안내문의 명령).

```bash
helm -n valkey uninstall valkey
```

`keepPvc: true`라서 uninstall 뒤에도 PVC(`valkey`)가 남는다(`helm.sh/resource-policy: keep`). `kubectl get pvc -n valkey`로 확인하고, 더 쓰지 않으면 `kubectl delete pvc -n valkey valkey`로 지운다.
