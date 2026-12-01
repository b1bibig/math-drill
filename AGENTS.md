# MathDrill — agent notes

## 문제집 사진 → 문제 재구성 (2026-12-01 결정)

문제집을 디지털로 옮길 때는 사진을 펴서 스캔본처럼 만드는 대신, **Haiku Vision으로 문제를 다시 조판(재구성)** 한다.

**Why:** 펼친 책 사진을 ML로 펴는 방식(DocRes/UVDoc + 글줄·여백 직선화 후처리, 집 PC `D:\docscan`)을 끝까지 시도했지만, 제본부 근처 왜곡과 단마다 다른 기울기가 남아 사용자가 "여전히 개별로"라고 판정했다. 반면 Haiku가 채팅 압축된 저해상도 사진(88~89쪽, 001~012번 + 개념 박스)을 쪽당 40~50초에 옮겼고, 원본과 한 줄씩 대조했을 때 내용 오류가 0건이었다.

**How to apply:**
- 쪽마다 Haiku 에이전트 하나를 병렬로 돌린다. 프롬프트는 `tools/problem-recon/prompt.md`.
- 에이전트는 HTML 조각만 쓰고, `tools/problem-recon/build.py`가 `template.html`(KaTeX auto-render)에 합친다. 이때 수식 안의 `<`·`>`를 `\lt`·`\gt`로 바꾼다. 안 바꾸면 브라우저가 `$x<a$`의 `<a`를 HTML 태그로 읽어 깨진다.
- PDF는 `node tools/problem-recon/render.js in.html out.png out.pdf`(Playwright, A4)로 만든다.
- 사람이 옮겨 적는 것과 같아서 틀릴 수 있다. 결과는 반드시 원본 사진과 한 줄씩 대조하고, `[?]` 표시는 확인한 뒤 지운다.
- Haiku는 문제 번호 옆 난이도 표식(●○ 기호)을 잘 못 읽는다. 읽히지 않으면 비워 둔다.
- 화살표 대응 같은 단순한 그림은 SVG로 다시 그려도 정확했다. 복잡한 그래프나 도형은 다시 그리지 말고 원본 사진에서 잘라 넣는다.
- 앱 쪽 OCR 모델 설정(브리프 1.3, Haiku Vision)과 같은 모델이라, 앱 안 기능으로 옮길 때도 이 프롬프트를 출발점으로 쓴다.

```sh
python3 tools/problem-recon/build.py tools/problem-recon/template.html out.html p88.html p89.html
node tools/problem-recon/render.js out.html out.png out.pdf
```
