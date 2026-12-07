# Cloud Logging 기본 로그 버킷(_Default)에서 Log Analytics(콘솔 이름: Observability Analytics)를 켠다 (이슈 #105).
# 목적: 백엔드(news-feed) JSON 로그를 콘솔의 Log Analytics 화면에서 SQL로 집계해 구간별 처리 시간을 분석한다.
#
# _Default 버킷은 GCP가 자동으로 만들고 지울 수 없다. 이 리소스는 새로 만들지 않고 기존 버킷 설정을 가져와 바꾼다.
# terraform destroy나 이 블록 삭제는 state에서만 빠지고 실제 버킷 설정은 그대로 남는다(provider 문서).
#
# 주의: enable_analytics는 한 번 켜면 끌 수 없다("Cannot be disabled once enabled", provider 문서).
#       그래서 롤백은 "끄기"가 아니라 "이 블록을 지워 Terraform 관리에서 빼기"뿐이다.
# 보관 기간은 지금 값(30일)을 그대로 적어, 이 변경으로 보관 기간이 바뀌지 않게 한다.
resource "google_logging_project_bucket_config" "default" {
  project          = var.project_id
  location         = "global"
  bucket_id        = "_Default"
  retention_days   = 30
  enable_analytics = true
}
