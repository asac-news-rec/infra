# 뉴스 순위 집계 DAG(태원 님, 5분마다)가 newsdb에 접속할 때 쓰는 DB 계정 news_ranker의 비밀번호 (이슈 #89).
# 값은 코드와 state에 넣지 않는다. 껍데기만 만들고 값은 사람이 줄바꿈 없이 넣는다.
# DB 계정과 권한은 SQL로 만든다(sql/newsdb/V6__news_rankings.sql).
# DAG는 airflow 네임스페이스에서 돌고 cloud-sql-proxy.airflow.svc:5432로 접속한다(PR #53 출입 규칙 안).
resource "google_secret_manager_secret" "news_db_ranker_password" {
  project   = var.project_id
  secret_id = "news-db-ranker-password"

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  labels = merge(local.labels, { purpose = "news-ranking" })

  # 지우면 넣어 둔 값도 사라진다.
  lifecycle {
    prevent_destroy = true
  }
}

# 이 Secret을 읽을 수 있는 것은 airflow 계정뿐이다(이 Secret 하나에만).
resource "google_secret_manager_secret_iam_member" "airflow_news_db_ranker" {
  project   = var.project_id
  secret_id = google_secret_manager_secret.news_db_ranker_password.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.ml_pipeline_sa_member
}
