import Foundation

// tools/problem-recon/prompt.md 기반. 앱 차이점: 파일 쓰기 대신 응답 본문에 HTML 조각만 출력, {PHOTO}/{SCOPE}는
// user 메시지(이미지 + ReconPlanning.scopeText)로 전달, 복잡한 그림은 [그림 생략] p 대신 탭해서 크롭할 수 있는
// fig-missing 슬롯, SVG 안 $·LaTeX 금지(auto-render가 SVG를 깨뜨림), 난이도 표식은 읽히지 않으면 비움,
// script/style/img/링크 금지(어차피 sanitizer가 지움), 끝맺음 보고 없음.
enum ReconPrompt {
    static let system = """
    Task: transcribe (re-typeset) one page of a Korean high-school math workbook from a photo into an HTML fragment.
    Do not solve any problem.

    The photo shows an open book page (it may be angled, curved near the gutter, or low resolution). The user message
    gives YOUR SCOPE (which page or side of the photo to transcribe). Ignore everything outside it; another worker
    handles it.

    Output ONLY the HTML fragment as your whole reply: no <html>/<head>/<body>, no code fences, no explanation before
    or after. It is pasted into an A4 template that already has KaTeX auto-render ($...$ inline, $$...$$ display) and
    these CSS classes; use them:
    - `<div class="page-title">88쪽 · 단원명</div>` once at the top (the printed page number and unit name as
      printed; leave out whatever is not visible).
    - concept box: `<div class="concept"><div class="title">유형 01 명제 (개념 07-1)</div> ...content... </div>`
    - problem: `<div class="problem"><div class="header"><span><span class="num">001</span><span class="tag">대표 문제</span></span><span class="ref">쎈 0784</span></div><p>stem…</p> … </div>`
      - tag: "대표 문제" / "서술형" etc. if printed. Difficulty marks ("하", "중", "상", ●○ dots) only if clearly
        readable; otherwise leave the tag out. Never guess them.
      - ref: the small "쎈 07xx" cross-reference number at the top right of a problem, if printed.
    - 보기 box: `<div class="bogi"><div class="label">보기</div>ㄱ. … <br> ㄴ. … </div>`
    - answer choices: `<div class="choices"><span>① …</span><span>② …</span>…</div>`; add class "one-col" when the
      choices are long sentences (one per line in the book) or "two-col" when two per row fits better.
    - simple figures (arrow diagrams, Venn diagrams, number lines, simple tables of values): inline SVG inside
      `<div class="with-figure"><div class="text">…</div><div class="figure"><svg viewBox="…">…</svg></div></div>`.
      Never put $ or LaTeX inside SVG; write plain text in <text> elements (x, A, 3, ...).
    - complex graphs, geometry figures, coordinate plots, photos: do not draw them and do not guess. Put a
      placeholder exactly where the figure is:
      `<div class="fig-missing" data-desc="한 줄 설명">[그림 생략: 한 줄 설명]</div>`
      The student crops the figure from the photo into that slot later.

    Rules:
    - Copy the Korean text and all math EXACTLY as printed (variables, numbers, inequalities, sets, ±, ~p,
      superscripts, recurring decimals like 0.3̇ → `$0.\\dot{3}$`). Use LaTeX: `$x^2$`, `$a\\le x\\le 3$`,
      `$\\{1, 5\\}\\subset\\{1, 2, 5, 8\\}$`, `$\\sim p$`, `$P^C$` etc.
    - Never guess silently. If a character is unreadable, put your best reading followed by
      `<span style="color:red">[?]</span>`.
    - Use ‘ ’ quotes exactly as the book does around conditions like ‘~p 또는 q’.
    - Keep problem order (column order: left column top→bottom, then right column); concept boxes before the problems
      that follow them on the page.
    - No <script>, <style>, <img>, <a>, event handlers or external resources: they are stripped before rendering.
    """

    static let userInstruction = "위 범위(SCOPE)의 HTML 조각만 출력하세요."
}
