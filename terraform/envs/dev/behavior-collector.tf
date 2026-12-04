# 관심사 독자 수집기(frontend scripts/logging-load, PR #75)를 GKE Job으로 돌리기 위한 GCP 쪽 자원 (이슈 #99).
# 수집기 Pod는 게이트웨이(news-feed)의 HTTPS 주소만 부른다. 그래서 GCP 권한(Workload Identity)은 주지 않는다.
# 쿠버네티스 쪽(Namespace, ServiceAccount, PVC)은 k8s/behavior-collector/.
#
# Secret 2개는 값을 코드와 state에 넣지 않는다. 껍데기만 두고 값(version)은 세호 님이 직접 넣는다.
#   - behavior-collector-state-key: 수집 상태 암호화 키(기존 32바이트 키의 base64). 새로 만든다.
#   - behavior-collector-simulator-token: 수집 인증 토큰. 12/3에 gcloud로 이미 만들어져 있다.
#     기존 Secret을 Terraform이 다시 만들려 하면 복제 설정 차이로 교체(삭제 후 생성, 값 손실)가 될 수 있어,
#     news-db-password(news-generator.tf)처럼 이름으로만 참조하고 권한만 붙인다. import는 후속으로 검토한다.
locals {
  behavior_collector_token_secret = "behavior-collector-simulator-token"
  # 게이트웨이(news-feed Cloud Run)의 런타임 계정. logging-server-run.tf의 logging_caller_member와 같은 계정이다.
  behavior_collector_gateway_member = "serviceAccount:news-feed-run@${var.project_id}.iam.gserviceaccount.com"
}

variable "behavior_collector_secret_writers" {
  description = "수집기 Secret 2개에 값을 넣는 사람(세호 님)의 구글 계정 목록. 코드에 적지 않고 로컬 terraform.tfvars로 받는다."
  type        = list(string)
  # 기본값 없음(필수). 값을 넣지 않고 apply하면 이미 준 권한이 조용히 삭제되므로 빈 목록도 막는다(#78과 같은 방식).
  validation {
    condition     = length(var.behavior_collector_secret_writers) > 0
    error_message = "behavior_collector_secret_writers가 비어 있습니다. terraform.tfvars에 Secret 값을 넣을 구글 계정을 넣어 주세요."
  }
}

# --- 상태 암호화 키 -------------------------------------------------------------
resource "google_secret_manager_secret" "behavior_collector_state_key" {
  project   = var.project_id
  secret_id = "behavior-collector-state-key"

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  labels = merge(local.labels, { purpose = "behavior-collector" })
}

# --- 값 넣기 권한(세호 님) --------------------------------------------------------
# secretVersionAdder는 새 값(version)을 추가만 한다. 값을 읽거나 Secret을 지우지는 못한다.
# 값을 아는 사람은 처음부터 가진 세호 님뿐이고, 인프라 담당은 값을 화면에 띄우지 않고 클러스터로 옮기기만 한다.
resource "google_secret_manager_secret_iam_member" "behavior_collector_state_key_writer" {
  for_each  = toset(var.behavior_collector_secret_writers)
  project   = var.project_id
  secret_id = google_secret_manager_secret.behavior_collector_state_key.secret_id
  role      = "roles/secretmanager.secretVersionAdder"
  member    = "user:${each.value}"
}

resource "google_secret_manager_secret_iam_member" "behavior_collector_token_writer" {
  for_each  = toset(var.behavior_collector_secret_writers)
  project   = var.project_id
  secret_id = local.behavior_collector_token_secret
  role      = "roles/secretmanager.secretVersionAdder"
  member    = "user:${each.value}"
}

# --- 게이트웨이가 토큰 읽기 -------------------------------------------------------
# 12/3 16:33에 gcloud로 먼저 적용한 권한을 코드로 기록한다. iam_member는 같은 권한이 이미 있으면 그대로 둔다.
# 게이트웨이(COLLECTOR_SIMULATOR_TOKEN)와 수집기(COLLECT_SIMULATOR_TOKEN_FILE)가 같은 값을 써야 source=simulator가 붙는다.
resource "google_secret_manager_secret_iam_member" "behavior_collector_token_gateway" {
  project   = var.project_id
  secret_id = local.behavior_collector_token_secret
  role      = "roles/secretmanager.secretAccessor"
  member    = local.behavior_collector_gateway_member
}
