# infra
Infrastructure as code: Terraform and Helm charts

## 현재 상태 (2026-12-18)

- 최종 발표(12/17)가 끝난 뒤, 12/18에 데이터를 백업하고 GCP 프로젝트 `final-project-513508`를 삭제했습니다(`DELETE_REQUESTED`). 클라우드 비용은 더 나가지 않습니다.
- 백업(DB 덤프, BigQuery, GCS 버킷, MLflow 기록, 운영 설정 스냅샷)은 팀원에게 뷰어로 공유한 구글 드라이브 폴더 「newsrec-backup-1218」에 있습니다. Secret 값은 들어 있지 않습니다.
- 이 저장소의 코드와 백업으로 새 GCP 프로젝트에 12/18 상태를 되살리는 순서는 `docs/restore-runbook.md`에 있습니다. 2027-01-17쯤까지는 프로젝트 owner가 `gcloud projects undelete`로 프로젝트를 그대로 되돌릴 수도 있습니다.

## 에이전트 하네스

AI 코딩 도구가 이 저장소에서 일할 때 따르는 규칙은 `AGENTS.md`와
`.claude/docs/`에 있고, 사람용 협업 규칙은 `CONTRIBUTING.md`에 있습니다.
이 규칙들은 이전 기수 팀의 [SKYAHO/Autoresearch-infra](https://github.com/SKYAHO/Autoresearch-infra)를
가져와 우리 프로젝트에 맞게 수정한 것입니다.

## 인프라 요청

인프라 자원이 필요하면 Issues → New issue → 인프라 요청 양식으로 요청합니다. Secret 값은 이슈에 적지 않습니다.
