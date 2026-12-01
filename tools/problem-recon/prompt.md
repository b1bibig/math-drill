# Haiku 재구성 프롬프트 (쪽 하나당 에이전트 하나, model: haiku)

`{PHOTO}`, `{PAGE}`, `{SCOPE}`, `{OUT}`를 채워서 사용한다.

---

Task: transcribe (re-typeset) a Korean high-school math workbook page from a photo into an HTML fragment. Write a file; do not solve any problem.

Photo: {PHOTO} — a phone photo of an open book (may be angled, curved near the gutter, low resolution). Use the Read tool to view it (you may view it more than once).

YOUR SCOPE: {SCOPE} (e.g. "the LEFT page only (page 88): concept boxes and problems 001–006. Ignore the right page; another worker does it.")

Output: write ONLY an HTML fragment (no <html>/<head>/<body>) to {OUT}. It is pasted into a template that already has KaTeX auto-render ($...$ inline, $$...$$ display) and these CSS classes — use them:
- `<div class="page-title">{PAGE}쪽 · 단원명</div>` once at the top
- concept box: `<div class="concept"><div class="title">유형 01 명제 (개념 07-1)</div> ...content... </div>`
- problem: `<div class="problem"><div class="header"><span><span class="num">001</span><span class="tag">대표 문제</span></span><span class="ref">쎈 0784</span></div><p>stem…</p> … </div>`
  - tag: "대표 문제" / "서술형" etc. if printed; difficulty mark ("하", "중", "상") only if clearly readable, otherwise omit the tag.
  - ref: the small "쎈 07xx" cross-reference number at the top right of each problem.
- 보기 box: `<div class="bogi"><div class="label">보기</div>ㄱ. … <br> ㄴ. … </div>`
- answer choices: `<div class="choices"><span>① …</span><span>② …</span>…</div>`; add class "one-col" when the choices are long sentences (one per line in the book) or "two-col" when two per row fits better.
- simple figures (arrow diagrams, number lines): inline SVG inside `<div class="with-figure"><div class="text">…</div><div class="figure"><svg …></svg></div></div>`. Complex graphs/geometry: write `<p style="color:red">[그림 생략: 한 줄 설명]</p>` instead of guessing.

Rules:
- Copy the Korean text and all math EXACTLY as printed (variables, numbers, inequalities, sets, ±, ~p, superscripts, recurring decimals like 0.3̇ → `$0.\dot{3}$`). Use LaTeX: `$x^2$`, `$a\le x\le 3$`, `$\{1, 5\}\subset\{1, 2, 5, 8\}$`, `$\sim p$`, `$P^C$` etc.
- Never guess silently. If a character is unreadable, put your best reading followed by `<span style="color:red">[?]</span>`.
- Use ‘ ’ quotes exactly as the book does around conditions like ‘~p 또는 q’.
- Keep problem order (column order: left column top→bottom, then right column); concept boxes before the problems that follow them on the page.

When done, reply in Korean in under 120 words: file path, and a list of every spot you marked [?] or were unsure about.
