# DropRadar Flutter 앱

디자인은 Pretendard 폰트(SIL OFL 1.1 무료, jsDelivr CDN 웹폰트)에 흰 배경·깔끔한 글자·절제된 파란 포인트의 생활코딩 느낌으로 통일했습니다. 날짜 색상 체계는 유지합니다. 이벤트가 끝난 뒤에도 날짜를 못 찾은 줄은 추적실패로 회색 표시하고(회색 칸 흰 ?/!), 마감일·발표일이 남아 있으면 피드에서 사라졌어도 만료로 표시하지 않습니다. 

![DropRadar 로고](assets/logo.png)

RSS 피드(`https://devtoxa.github.io/drop_radar/rss.xml`)를 가져와
Flutter 안에서 JSON 구조로 변환해 보여주는 학습용 앱입니다.

> 2026-12-21 기준 정리. 앱바 로고에는 BETA 배지가 붙어 있습니다. 이후 기능이 바뀌면 이 문서를 함께 업데이트합니다.
> 수집·의미분석·RSS와 이 앱은 단일 저장소
> [devtoxa/drop_radar](https://github.com/devtoxa/drop_radar)에서 함께
> 관리합니다. 앱 소스는 저장소의 `flutter/` 폴더입니다.
> 앱 주소: https://devtoxa.github.io/drop_radar/app/

- 앱을 열면 **Search가 메인**으로 먼저 나옵니다. 하단 탭은 Search·캘린더·즐겨찾기입니다.
  Search 탭은 검색과 목록을 하나로 합쳐, 상단 검색 영역
  아래에 이벤트 목록이 바로 이어집니다. 검색하면 같은 화면에서 목록이
  관련도 순 결과로 바뀌고(검색 후에는 로고를 접어 목록을 넓게 봄),
  "검색 지우기"로 전체 목록(마감 임박 순)으로 돌아갑니다.
  인기 키워드 칩과 추천 검색어는 없습니다. 타이핑하는 동안에는
  목록이 바뀌지 않고, 엔터를 치거나 검색창 옆 **검색 버튼**을
  누르면 그때 검색 결과(관련도 순)로 넘어갑니다.
  검색은 키워드 중심입니다. 검색어가 경품명·이벤트명에 직접 일치하는
  항목을 가장 강하게 반영하고, 동의어 확장(폰↔스마트폰,
  상품권↔쿠폰·기프트카드 등)은 직접 일치가 없을 때만 약하게 반영해
  키워드와 무관한 결과가 섞이지 않게 합니다(띄어쓰기 무시, 외부 API 없음).
  검색 결과에서는
  동의어·연관어 이벤트가 정확한 일치 아래에 약하게 따라옵니다.
  검색은 먼저 키워드 정확 일치(경품명·이벤트명 등)를 찾고, 정확히
  일치하는 결과가 없으면 검색 태그·동의어·글자 유사도로 찾은
  "비슷한 검색 결과"를 표시합니다(임베딩 벡터는 쓰지 않음).
  검색어와 카테고리 필터는 함께 적용됩니다. 카테고리·즐겨찾기 필터가
  걸린 상태에서는 비슷한 결과도 뜨지 않고 0건으로만 표시되며,
  카테고리가 "전체"이고 비슷한 결과도 없을 때만 다른 경품을
  추천으로 보여줍니다. 각 행 아래에는 조회수와 즐겨찾기 수가 작은
  숫자로 표시되며, 행을 누르면 조회 1회가 기록되고 이동 확인
  모달이 열립니다. 조회 기록은 이벤트 id와 시각만 저장하고,
  즐겨찾기 수는 개수만 집계해 누가 눌렀는지는 노출하지 않습니다.
  검색창 아래에는 관리자 봇 설정에서 켜진 수집 출처가 작은
  글씨로 표시됩니다(차단·수집 불가 소스는 표시하지 않음).
  검색창 placeholder 예시는 실제 목록에 정확히 있는 키워드만
  보여줍니다.
- 즐겨찾기 탭은 비로그인에서 희미하게 표시되고 누르면 로그인 안내
  다이얼로그가 뜨며, 로그인하면 선명해집니다.
  Search의 **카테고리 필터**와 캘린더 컨트롤의
  **"즐겨찾기만" 토글**은 로그인 상태에서만 표시됩니다.
  즐겨찾기 우선 정렬·강조 배치는 하지 않습니다.
- **즐겨찾기 관리 뷰**: 즐겨찾기 목록을 표 형태로 모아 보고 별 해제로
  관리합니다. 오른쪽 위 회원정보 메뉴의 "즐겨찾기 관리"로도 이동할 수
  있습니다(로그인 상태에서만 표시). 상품명이 없는 즐겨찾기도 여기서
  볼 수 있고, 이미 지난 것(종료일 경과·피드에서 사라짐)은 아래쪽에
  취소선+회색+**만료됨** 배지로 표시됩니다. 정렬은 마감 임박순,
  지난 것은 아래로 보냅니다.
- **Search 뷰**: 상단 검색 + 엑셀 표 느낌 격자(★ | 경품명/이벤트명 | 기간),
  카테고리·즐겨찾기 필터, 검색 전 마감 임박 순·검색 후 관련도 순,
  페이지당 8개 페이징. 모바일(520px 미만)에서도 기간은 시작·마감·발표
  세 줄로 년도까지 표시하고(예: 시작: 2026.12.21), 표 여백·글자를
  좁혀 가로 넘침 없이 표시합니다(즐겨찾기 표도 동일).
  검색어를 입력한 뒤 엔터나 옆 검색 버튼을 누르면 검색됩니다.
- **캘린더 뷰**: 상단 탭에서 월간/연간으로 나눠 봅니다. 모든 보기는 잔디 형태로 통일해, 칸 색이 진할수록 그날 이벤트가 많습니다. 월간 날짜 칸은 시작(초록)·마감(빨강)·발표(파랑) 세 줄의 색 농도와 건수로 표시하고, 즐겨찾기한 이벤트의 상품명을 작은 글씨 리스트로 함께 적습니다(넘치면 말줄임·+N건). 연간 탭은 연도 필터와 함께 한 해를 시작/마감/발표 세 표로 보여주며, 모바일에서 표가 화면보다 넓으면 올해는 이번 달, 다른 해는 선택한 달 위치로 가로 스크롤이 자동 이동합니다. 날짜 칸을 눌러도 모달은 열리지 않고 선택 표시만 바뀝니다. 캘린더에는 날짜 있는 이벤트만 표시하고, 일부 날짜만 있는 이벤트는 있는 날짜로 표시합니다. 날짜가 하나도 없는 이벤트는 캘린더에 넣지 않습니다. 즐겨찾기한 이벤트가 있는 날짜는 월간 칸 상품명 리스트와 잔디 줄 별(★), 연간 표 칸 별(★)로 표시됩니다. 즐겨찾기 별은 지난 날짜여도 노란색 마크로 표시됩니다(캘린더 화면 범례는 표시하지 않고 도움말에서 설명합니다). 즐겨찾기만 토글을 켜면 월간·연간 표시도 즐겨찾기 기준으로 계산됩니다. 선택한 월간/연간 탭과 날짜 칸은 진한 테두리·배경색·체크 표시로 강조됩니다.
- 즐겨찾기는 Supabase 정규화 테이블에 회원별로 저장 (RLS로 본인 것만).
  즐겨찾기 관리 탭과 Search 즐겨찾기 필터에서는 피드에서 사라졌거나
  종료일이 지난 즐겨찾기도 회색 **만료됨** 배지와 함께 표시됩니다.
  동일 이벤트(병합된 guid·같은 링크·이벤트명+상품명+마감일이 같은 항목)는
  그룹으로 묶여, 하나를 즐겨찾기하면 전체가 함께 즐겨찾기되고 해제할 때도
  함께 해제됩니다. 여러 개가 한 번에 처리되면 "동일한 이벤트 N개가 함께
  즐겨찾기 처리됐어요" 안내가 뜹니다. 즐겨찾기 목록에는 동일 이벤트가
  대표 한 건만 표시됩니다.
- 기간 각 줄 왼쪽 아이콘으로 날짜 유무를 표시합니다. 날짜가 있으면
  종류 색으로 꽉 채우고, 추적중은 종류 색 배경에 흰색 ?,
  직접 확인 필요는 흰색 !, 지난 날짜는 회색 사각형입니다. 기간은 세 줄로
  년도까지 표시하고, 날짜가 없는 줄은 추적중 또는 직접 확인 필요로
  표시합니다. 시작 날짜가 지나지 않았으면 초록, 지났으면 회색입니다.
  날짜가 하나도 없는 이벤트는 Search·즐겨찾기 목록에서 세 줄 모두
  흰색 ?/! 아이콘으로 보입니다.
  Search·즐겨찾기에 공통 적용.
- 날짜 색 규칙은 전 뷰 공통: 시작일 초록 / 마감일 빨강 / 발표일 파랑,
  지난 이벤트(마감일 경과·피드에서 사라짐)는 Search·캘린더·즐겨찾기에서
  회색으로 표시합니다. Search 목록·즐겨찾기는
  회색 배경+취소선+"만료됨" 배지(목록 아래쪽)로 표시됩니다. 연간 표는
  이벤트가 없는 칸을 회색으로 채우지 않고 옅은 테두리만 표시하며,
  지난 날짜 칸은 회색 농도로 건수 표시합니다(지난 즐겨찾기 별만 회색).
- RSS는 누적이 아니라 업데이트 방식입니다. 이미 있는 이벤트는 기존
  항목이 수정되고, RSS에서 빠진 항목도 아카이브(`data.json`)에는 남습니다.
- 실제 경품명이 확인된 이벤트만 Search/캘린더에 표시합니다.
  경품명이 비어 있는 항목은 의미분석으로 채워진 뒤에 나타납니다.
  이미 즐겨찾기한 경품명 없는 항목은 즐겨찾기 관리 탭(과 Search
  "즐겨찾기만")에서 예외로 보여줘 해제/만료 확인이 가능합니다.
- 빈 날짜는 "미정"이 아니라 상태에 따라 **추적중** 또는
  **직접 확인 필요** 두 값 중 하나로 표시합니다. robots.txt로 날짜
  수집이 막혔거나 응모 근거가 부족한 항목은 직접 확인 필요입니다
- 로그인: Supabase 이메일/비밀번호 직접 입력 + Google 로그인
- 앱바: DropRadar 로고를 누르면 Search 메인으로 돌아가며 검색·필터·페이지가 초기화되고,
  도움말 아이콘으로 사용법 페이지, 회원정보 메뉴에서 즐겨찾기 관리 이동,
  오른쪽 위 전원 버튼으로 종료 확인 모달을 엽니다.
  웹에서는 창이 안 닫히면 탭을 닫으라는 안내 화면으로 대체됩니다.
- 테마: Pretendard 폰트 + 흰 배경·깔끔한 글자·절제된 파란 포인트의 생활코딩 느낌, 둥근 카드

## 실행 순서

### 1. Supabase 준비 (한 번만)
1. Supabase 대시보드 → **SQL Editor** → `supabase.sql` 내용을 붙여넣고 **Run**
2. **Authentication → Sign In/Providers**에서 **Email 켜기**, **Google도 켜기**
   - Google을 켜려면 Google Cloud Console에서 OAuth 클라이언트 ID를 만들어야 합니다.
     1. [Google Cloud Console](https://console.cloud.google.com/apis/credentials) → **사용자 인증 정보 만들기 → OAuth 클라이언트 ID → 웹 애플리케이션**
     2. **승인된 리디렉션 URI**에 Supabase 콜백 주소 입력:
        `https://vsnxiflwjdhrkofzvejc.supabase.co/auth/v1/callback`
        (정확한 주소는 Supabase Google Provider 설정 화면에 표시됩니다)
     3. 발급된 **Client ID**와 **Client Secret**을 Supabase Google Provider 설정에 입력하고 저장
   - Client Secret은 Supabase 설정 화면에만 넣고, 코드나 저장소에는 넣지 마세요.
3. **Authentication → URL Configuration → Redirect URLs**에 아래 두 주소 추가
   - `http://localhost:8080/**` (로컬 실행)
   - `https://devtoxa.github.io/drop_radar/app/**` (온라인 배포)
   (기존 `http://localhost:3000/**`은 Next.js용이라 지우지 마세요. Site URL도 그대로 둡니다.)
4. **Project Settings → API**에서 Project URL과 publishable key 확인

### 2. 키 넣기
`lib/main.dart` 맨 위 두 줄을 본인 값으로 교체하세요.

```dart
const supabaseUrl = 'https://vsnxiflwjdhrkofzvejc.supabase.co'; // 서울 리전 프로젝트
const supabasePublishableKey = 'sb_publishable_...';
```

> secret key(`sb_secret_...`)는 앱에 넣으면 안 됩니다. publishable key만 넣으세요.
> 키를 안 넣어도 Search와 캘린더는 동작하고, 즐겨찾기만 비활성화됩니다.

### 3. Flutter 프로젝트에 넣고 실행
새 프로젝트를 만들고 이 폴더의 `lib/main.dart`와 `pubspec.yaml`을 덮어쓰세요.

```bash
flutter create drop_radar
# 이 폴더의 lib/main.dart, pubspec.yaml 복사
flutter pub get
flutter run -d chrome --web-port=8080
```

## 구조 메모 (학습 포인트)

- `fetchEvents()`: RSS XML → `List<Map<String, String?>>`(JSON 구조) → `PrizeEvent` 모델.
  JSON 파일을 따로 만들지 않고 매번 변환합니다.
- 테이블은 정규화해서 3개로 나뉩니다. 회원 테이블은 따로 만들지 않고 `auth.users`를 그대로 씁니다.

  ```
  auth.users ─1:N─ prize_favorites ─N:1─ prize_events ─N:1─ event_categories
  ```

  - `auth.users`: 회원 (Supabase Auth 관리, 이메일·비밀번호·가입일)
  - `event_categories`: 카테고리 이름만 (중복 없음)
  - `prize_events`: 이벤트 정보는 여기 한 곳에만 (RSS guid가 PK)
  - `prize_favorites`: 회원↔이벤트 연결만 (`user_id`, `event_id`, 추가일)
  - `bot_settings`: 관리자 페이지의 봇 전체/소스별 on/off (관리자 계정
    `louis.develog@gmail.com`, `toxa-dev@naver.com`만 쓰기 가능)
  - 같은 이벤트를 여러 회원이 즐겨찾기해도 이벤트 정보는 1행만 저장됩니다.
  - 별을 누르면 카테고리 → 이벤트 → 즐겨찾기 순서로 upsert하고,
    즐겨찾기 목록은 조인(`prize_events(*, event_categories(name))`)으로 가져와 Search 필터에 병합합니다.
- 즐겨찾기 키는 RSS `guid`(`event_id`)라서, 피드에서 항목이 사라져도
  `prize_events`에 정보가 남아 즐겨찾기 관리 탭에 계속 보입니다.
- 별 토글은 `upsert(onConflict: 'user_id,event_id')` / `delete`로 처리합니다.
- 캘린더는 패키지 없이 직접 그린 월간/연간 잔디 뷰입니다.
- RSS 항목 필드는 15개(기본 7개 + `dropradar:` 8개)뿐이며, 앱은 `status` 하나로 추적중/직접 확인 필요 표시를 판정합니다. 내부 판정값은 RSS에 실리지 않습니다.

## GitHub Pages 배포 (온라인 동작)

단일 저장소 `devtoxa/drop_radar`의 `.github/workflows/deploy-app.yml`이
`flutter/` 변경 푸시 시 Flutter Web을 빌드해 `docs/app/`에 커밋하고,
GitHub Pages(`main` 브랜치 `/docs`)로 배포합니다.
주소: `https://devtoxa.github.io/drop_radar/app/`

별도 저장소를 만들거나 Pages Source를 바꿀 필요는 없습니다. 옛
`drop_radar_flutter` 저장소는 삭제됐고 현재 주소가 아닙니다.

주의:

- `main.dart`의 Supabase URL/publishable key를 넣은 상태로 푸시해야
  온라인에서도 즐겨찾기가 동작합니다. publishable key는 공개돼도 되는 키이고,
  secret key는 절대 넣지 마세요.
- Supabase **Authentication → URL Configuration → Redirect URLs**에
  `https://devtoxa.github.io/drop_radar/app/**`도 추가하세요.
  (로컬용 `http://localhost:8080/**`와 함께 둘 다 유지)
- RSS 피드는 이미 공개 주소에서 가져오므로 온라인에서도 그대로 동작합니다.

## 파일 구조

```
lib/main.dart                    앱 전체 (뷰·모델·RSS 변환·Supabase 연동)
pubspec.yaml                     패키지 (material_ui, supabase_flutter, http, xml, url_launcher)
supabase.sql                     테이블·RLS·GRANT·마이그레이션 (SQL Editor에서 실행)
assets/                          로고/아이콘 PNG
web/                             Flutter Web 스캐폴드 (파비콘·매니페스트 포함)
.vscode/launch.json              로컬 실행 포트 8080 고정
(저장소 루트) .github/workflows/deploy-app.yml  flutter/ 푸시 시 Flutter Web 빌드 → docs/app 배포
.gitignore                       로컬 빌드 산출물·비밀값 파일 제외
```

## 설정 상태 (2026-12-21 기준)

- Google 로그인: OAuth 클라이언트 생성·Supabase Google Provider
  활성화·동의 화면 게시까지 완료돼 일반 사용자도 로그인할 수 있습니다.
- Supabase Redirect URLs에 로컬(`http://localhost:8080/**`)과
  온라인(`https://devtoxa.github.io/drop_radar/app/**`) 주소가
  등록돼 있습니다.
- 서울 리전 프로젝트(ref `vsnxiflwjdhrkofzvejc`)에서 Google 로그인과
  즐겨찾기 쓰기를 확인했습니다.
- 관리자 페이지 봇 토글: 전체 토글을 켜면 소스별 토글이 모두 켜지고
  끄면 모두 꺼지며, 소스 개별 변경 시 전체 토글은 전부 켜짐/전부
  꺼짐/일부만 켜짐으로 표시됩니다. 구글 뉴스는 수집 불가, 퀘이사존은
  403 차단으로 둘 다 토글이 비활성화돼 전체 토글을 켜도 켜지지
  않습니다.
- 2026-12-21 확인 당시 관리자 설정 `bot_enabled=true`로 수집 봇 전체는
  켜진 상태였고, 소스 토글은 컴퓨존·다나와·빙 뉴스·뽐뿌 켜짐,
  수동 수집 후 아카이브 76건·RSS 53건입니다.
- 소개 영상(유튜브 일부공개): https://youtu.be/2h_cSDLRL5Y
- 네이버 블로그 소개 글: https://blog.naver.com/dev_toxa/224523871785

## 비용

전부 무료 범위에서 동작합니다. 공개 저장소 GitHub Actions/Pages와
Supabase 무료 플랜만 사용하며, 유료 플랜 전환이나 결제수단 등록은
없습니다.

관리자 페이지에는 회원수와 방문수(오늘/전체) 통계가 표시됩니다. 방문 기록은 시각만 저장하며 이메일·IP 등 개인 식별 정보는 남기지 않습니다. 통계용 SQL은 `flutter/supabase.sql`의 관리자 통계 부분입니다.
