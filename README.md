# 복면가왕 투표

학교 축제 복면가왕 행사용 모바일 투표 웹앱이에요. 학번과 이름으로 입장하고, 라운드마다 학번 1표, 폰 1표만 투표할 수 있어요.

- 학생용: https://pulmang.github.io/masked-vote/
- 관리자: https://pulmang.github.io/masked-vote/#admin (어드민 코드는 학생자치회에 물어보세요)

## 파일
- `index.html`: 학생 화면과 관리자 화면이 모두 들어 있는 웹페이지 (GitHub Pages로 배포)
- `styles.css`와 `assets/`: 학생·관리자·현장 결과 화면에 사용되는 스타일과 이미지
- `setup.sql`: Supabase(무료 DB)에 처음 한 번 실행하는 설치 SQL. 맨 아래 어드민 코드를 바꾸고 실행하세요.

복면가왕 로고는 위키미디어 공용의 Cramk777 파일을 수정 없이 사용했어요. [로고 원본](https://commons.wikimedia.org/wiki/File:The_King_of_Mask_Singer_logo.png) · [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)

## 구조
- 서버: Supabase. 테이블은 웹에서 직접 못 읽고, `setup.sql`의 함수로만 접근해요. 중복 투표는 DB의 unique 규칙으로 막아요.
- `index.html` 위쪽의 `SUPABASE_URL`과 `SUPABASE_KEY`는 공개용(publishable) 키라서 올려도 괜찮아요. secret 키나 service_role 키는 절대 올리지 마세요.
- 어드민 코드나 DB 비밀번호는 이 저장소에 올리지 마세요.

## 수정하는 법
1. `index.html`을 고쳐서 커밋하면 1~2분 뒤 사이트에 반영돼요.
2. DB 함수를 바꾸려면 Supabase의 SQL Editor에서 해당 `create or replace function ...`만 다시 실행하세요. 테이블을 지우는 맨 위 `drop table` 부분은 실제 데이터가 있으면 실행하지 마세요.
3. 학생 명단(학번, 이름)은 관리자 화면에서 바꾸지 않고 Supabase DB의 students 테이블에 직접 넣어요. 지금 617명(1~2학년)이 들어 있어요.
