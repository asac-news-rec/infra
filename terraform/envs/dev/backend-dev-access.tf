# 백엔드 개발자가 기한부 DB 계정 news_backend_dev(sql/newsdb/V13__backend_dev_role.sql)로 newsdb에 접속하기 위한 GCP 권한.
# 이슈 #125. 요청: 태원 님 12/11 "주말 작업용 DB 편집 권한". 관리자 비밀번호 대신 후보선정 표만 고칠 수 있는 계정을 준다.
# 접속 길은 두 가지를 모두 연다. DB는 길과 상관없이 계정 이름·비밀번호로만 확인한다.
#   ① 배스천 경유: bastion_users에 있으면 이미 가능(bastion.tf). 여기서는 추가하지 않는다.
#   ② 로컬 PC의 Cloud SQL Auth Proxy: roles/cloudsql.client가 필요하다(아래).
# 모든 권한은 backend_dev_access_expires 시각에 IAM 조건으로 자동 만료된다. DB 계정도 같은 날 VALID UNTIL로 만료된다.
# 만료 뒤에는 backend_dev_users를 빈 목록으로 바꿔 apply해서 바인딩을 지운다(만료된 바인딩은 효과는 없지만 남아 있다).

variable "backend_dev_users" {
  description = "기한부 DB 계정을 쓰는 백엔드 개발자. 예: [\"user:name@gmail.com\"]. 이메일이 들어가므로 terraform.tfvars에만 적는다."
  type        = list(string)
  default     = []
}

variable "backend_dev_access_expires" {
  description = "IAM 권한 만료 시각(RFC 3339, UTC). 기본값은 2026-12-19 00:00 KST."
  type        = string
  default     = "2026-12-18T15:00:00Z"
}

# DB 계정 news_backend_dev의 비밀번호. 값은 코드와 state에 넣지 않는다. 껍데기만 만들고 값은 사람이 줄바꿈 없이 넣는다.
resource "google_secret_manager_secret" "news_db_backend_dev_password" {
  project   = var.project_id
  secret_id = "news-db-backend-dev-password"

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  labels = merge(local.labels, { purpose = "backend-dev" })

  # 지우면 넣어 둔 값도 사라진다.
  lifecycle {
    prevent_destroy = true
  }
}

# 비밀번호 Secret 하나만 읽을 수 있다(만료 시각까지).
resource "google_secret_manager_secret_iam_member" "backend_dev_password" {
  for_each = toset(var.backend_dev_users)

  project   = var.project_id
  secret_id = google_secret_manager_secret.news_db_backend_dev_password.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = each.value

  condition {
    title       = "backend-dev-expires"
    description = "기한부 DB 계정 비밀번호 읽기 권한 자동 만료"
    expression  = "request.time < timestamp(\"${var.backend_dev_access_expires}\")"
  }
}

# 로컬 PC에서 Cloud SQL Auth Proxy로 연결할 자격(만료 시각까지).
# 범위: 프로젝트 수준이라 이 프로젝트의 모든 Cloud SQL 인스턴스에 "연결 자격"이 생긴다(지금 news-rec-pg 하나).
# 연결 자격만으로는 DB에 들어갈 수 없고, DB 계정 비밀번호가 따로 필요하다. Cloud SQL은 인스턴스 단위 IAM이 없다.
resource "google_project_iam_member" "backend_dev_cloudsql_client" {
  for_each = toset(var.backend_dev_users)

  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = each.value

  condition {
    title       = "backend-dev-expires"
    description = "기한부 Cloud SQL 연결 자격 자동 만료"
    expression  = "request.time < timestamp(\"${var.backend_dev_access_expires}\")"
  }
}
