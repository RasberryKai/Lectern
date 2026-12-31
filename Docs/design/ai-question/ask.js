// Clickable question prompt. Start state comes from <body data-start="ask|own|done|skip">.
const SEND = `<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 19V5M6 11l6-6 6 6"></path></svg>`, MARK = `<svg class="dm" width="18" height="18" viewBox="0 0 256 256" aria-hidden="true"><path pathLength="1" d="M50 32h44v114.4l90.5-52.2 22 38.1L50 222.6z"></path></svg>`;
const Q = 'You have two cards about that. Which one do you mean?';
const OPTS = [['Card 7', 'How do you calculate the weighted average cost per unit?', 'Card 7 is one sentence now.'], ['Card 9', 'When does the weighted average change?', 'Card 9 is one sentence now.'], ['Both', '', 'Cards 7 and 9 are one sentence each now.']];
const SKIP = 'I shortened card 7, because its answer was the longest. Card 9 is unchanged.';
const log = document.querySelector('.log'), slot = document.querySelector('.slot');
const esc = (s) => s.replace(/[&<>"]/g, (c) => '&#' + c.charCodeAt(0) + ';');
const me = (s) => `<div class="mq"><div class="me">${esc(s)}</div></div>`, ai = (s) => `<div class="ai">${esc(s)}</div>`;
const first = me('Make the card about weighted average shorter.');
let timer;

function ask(own, text = '', fresh = false) {
  clearTimeout(timer);
  log.innerHTML = first;
  slot.innerHTML = `<div class="qst" role="group" aria-label="Question"${fresh ? ' data-fresh' : ''}><div class="qh"><p>${Q}</p><button type="button" class="lnk q">Skip</button></div><div class="picks">`
    + OPTS.map((o, i) => `<button type="button" class="pick"><span class="ky">${i + 1}</span><b>${o[0]}</b><span>${o[1]}</span></button>`).join('')
    + (own ? `<div class="pick own"><span class="ky">4</span><textarea rows="1" aria-label="Your answer" placeholder="Type your answer">${esc(text)}</textarea><button type="button" class="send" aria-label="Send answer">${SEND}</button></div>`
           : '<button type="button" class="pick"><span class="ky">4</span><b>Other</b></button>') + '</div></div>';
  const picks = [...slot.querySelectorAll('button.pick')];
  const act = (i) => i < OPTS.length ? close(OPTS[i][0], OPTS[i][2]) : ask(true);
  picks.forEach((b, i) => { b.onclick = () => act(i); });
  slot.querySelector('.lnk').onclick = () => close(null, SKIP);
  const field = slot.querySelector('textarea');
  slot.firstChild.onkeydown = (e) => { if (e.target !== field && +e.key >= 1 && +e.key <= 4) { e.preventDefault(); +e.key === 4 && field ? field.focus() : act(+e.key - 1); } };
  if (!field) return;
  const button = slot.querySelector('.send'), sync = () => { button.disabled = !field.value.trim(); };
  const send = () => { if (field.value.trim()) close(field.value.trim(), 'Done. I changed it the way you wrote.'); };
  field.oninput = sync; button.onclick = send; sync(); field.focus(); field.setSelectionRange(text.length, text.length);
  field.onkeydown = (e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send(); } if (e.key === 'Escape') { e.preventDefault(); ask(false); slot.querySelector('button.pick:last-child').focus(); } };
}

// answer === null means skipped. The question stays in the chat as normal AI text.
function close(answer, reply, instant) {
  const chat = first + ai(Q) + (answer === null ? '<p class="und">Skipped</p>' : me(answer));
  log.innerHTML = chat + `<div class="think"><p>${MARK}<b>Changing your cards</b></p><span><i></i></span></div>`;
  slot.innerHTML = `<div class="comp"><div class="crow"><textarea rows="1" aria-label="Message" placeholder="@ adds slides, cards, lectures"></textarea><button type="button" class="send" aria-label="Ask again">${SEND}</button></div></div>`;
  slot.querySelector('.send').onclick = () => ask(false, '', true);
  const done = () => { log.innerHTML = chat + ai(reply); };
  clearTimeout(timer);
  if (instant) done(); else timer = setTimeout(done, 1500);
}

({ ask: () => ask(false), own: () => ask(true, 'Card 9, but keep the example'), done: () => close(OPTS[0][0], OPTS[0][2], true), skip: () => close(null, SKIP, true) })[document.body.dataset.start]();
