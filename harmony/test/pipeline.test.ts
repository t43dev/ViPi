import './mocks/globals';
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'fs';
import { handlers, security } from './mocks/ime';
import { granted } from './mocks/ability';
import { sound } from './mocks/audio';
import { keyboardController } from '../entry/src/main/ets/ime/KeyboardController';
import { dataFile, KeyInput, KeyKind } from '../entry/src/main/ets/common/Engine';
import { PICK_TOGGLE, Shift } from '../entry/src/main/ets/ime/Board';
import v from './mocks/libvipi';

/** Ô nhập giả theo đúng mô tả API: chữ tạm (preview) là một đoạn trong văn bản, finish thì thành chữ thật. */
class Client {
  text = '';
  cursor = 0;
  preview: [number, number] | null = null;
  actions: string[] = [];
  constructor(public attr: any) {}
  getEditorAttributeSync() { return this.attr; }
  insertTextSync(t: string) {
    if (this.preview) throw new Error('insertText while preview is active');
    this.text = this.text.slice(0, this.cursor) + t + this.text.slice(this.cursor);
    this.cursor += t.length;
  }
  deleteForwardSync(n: number) {
    if (this.preview) throw new Error('deleteForward while preview is active');
    const s = Math.max(0, this.cursor - n);
    this.text = this.text.slice(0, s) + this.text.slice(this.cursor);
    this.cursor = s;
  }
  getForwardSync(n: number) { return this.text.slice(Math.max(0, this.cursor - n), this.cursor); }
  getBackwardSync(n: number) { return this.text.slice(this.cursor, this.cursor + n); }
  setPreviewTextSync(t: string, r: { start: number; end: number }) {
    if (!this.attr.isTextPreviewSupported) { const e: any = new Error('no preview'); e.code = 12800011; throw e; }
    if (r.start !== -1) throw new Error('only whole-preview replace is used');
    const [s, e] = this.preview ?? [this.cursor, this.cursor];
    this.text = this.text.slice(0, s) + t + this.text.slice(e);
    this.preview = [s, s + t.length];
    this.cursor = s + t.length;
  }
  finishTextPreviewSync() { this.preview = null; }
  moveCursorSync(d: number) { this.cursor = Math.max(0, Math.min(this.text.length, this.cursor + (d === 4 ? 1 : d === 3 ? -1 : 0))); }
  sendKeyFunction(a: number) { this.actions.push('fn' + a); return Promise.resolve(true); }
  sendExtendAction(a: number) { this.actions.push('ext' + a); return Promise.resolve(); }
  get shown() { return this.preview ? this.text.slice(0, this.preview[0]) + '[' + this.text.slice(this.preview[0], this.preview[1]) + ']' + this.text.slice(this.preview[1]) : this.text; }
}

const ctx: any = {
  filesDir: process.env.FILES_DIR, config: { colorMode: 1 }, applicationInfo: { name: 'dev.t43.vipi' },
  getApplicationContext: () => ({ on: () => 1, off: () => {} }), startAbility: async () => {},
};
keyboardController.onCreate(ctx);

let fails = 0;

async function packagedFiles() {
  const dir = `${__dirname}/fresh`;
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(`${dir}/suggest-999`, { recursive: true });
  const names = ['a.bin', 'b.bin', 'c.bin', 'd.txt'];
  const parts = names.map((_, i) => Buffer.alloc(1500000 * i + 7, 0).map((_, n) => (n * 31 + i * 17) & 255));
  const pad = 4099;
  writeFileSync(`${dir}/app.hap`, Buffer.concat(parts.flatMap((p) => [Buffer.alloc(pad, 255), p])));
  let open = 0;
  const fds: Record<string, number> = {};
  const fresh: any = {
    filesDir: dir,
    resourceManager: {
      getRawFdSync: (raw: string) => {
        const i = names.indexOf(raw.split('/')[1]);
        open++;
        fds[raw] = openSync(`${dir}/app.hap`, 'r');
        const offset = parts.slice(0, i).reduce((sum, p) => sum + p.length, 0) + pad * (i + 1);
        return { fd: fds[raw], offset, length: i < 0 ? 1 << 30 : parts[i].length };
      },
      closeRawFdSync: (raw: string) => { closeSync(fds[raw]); open--; },
    },
  };
  const paths = await Promise.all([...names, names[3]].map((n) => dataFile(fresh, 'suggest', n)));
  expect('packaged models are copied out byte for byte', String(names.every((_, i) => readFileSync(paths[i]).equals(parts[i]))), 'true');
  expect('copies of an older version are removed', String(existsSync(`${dir}/suggest-999`)), 'false');
  const failed = await dataFile(fresh, 'suggest', 'missing.bin').then(() => 'no', () => 'yes');
  expect('a copy that fails leaves no model behind', failed + existsSync(`${dir}/suggest-1000/missing.bin`), 'yesfalse');
  expect('every package file is closed again', String(open), '0');
  expect('no half-copied model for the good files', String(readdirSync(`${dir}/suggest-1000`).filter((n) => names.includes(n)).length), '4');
  rmSync(dir, { recursive: true });
}
function start(attr: any): Client {
  const c = new Client({ inputPattern: 0, enterKeyType: 0, isTextPreviewSupported: false, ...attr });
  handlers['inputStart']({ hide: async () => {} }, c);
  return c;
}
function type(s: string) {
  for (const ch of s) {
    if (ch === ' ') keyboardController.onKey(new KeyInput(KeyKind.SPACE));
    else if (ch === '⌫') keyboardController.onKey(new KeyInput(KeyKind.BACKSPACE));
    else if (ch === '⏎') keyboardController.onKey(new KeyInput(KeyKind.ENTER));
    else keyboardController.onKey(KeyInput.char(ch));
  }
}
function expect(name: string, got: string, want: string) {
  const ok = got === want;
  if (!ok) fails++;
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}: ${JSON.stringify(got)}${ok ? '' : ' want ' + JSON.stringify(want)}`);
}
function mode(): number { return (keyboardController as any).last.mode; }
function toVietnamese() { if (mode() === 1) keyboardController.onPickInput(PICK_TOGGLE); }
function toChinese() { if (mode() !== 1) keyboardController.onPickInput(PICK_TOGGLE); }

let c = start({});
type('treen ');
expect('auto switch EN→VI on word end', c.text, 'trên ');
type('server ');
expect('English word in VI mode goes back to English', c.text, 'trên server ');
c = start({});
type('treen ');
type('⌫⌫');
expect('second backspace right after auto switch restores keys', c.text, 'treen');
c = start({});   // lại ở tiếng Anh sau khi hoàn tác
type('treen ');
type('⌫');
expect('first backspace after auto switch only takes the space (D61)', c.text, 'trên');
type(',');
expect('a comma after that backspace keeps the fix', c.text, 'trên,');
type(' ⌫⌫');   // phím khác chen vào: hai Backspace chỉ xoá như thường
c = start({});
type('server ');   // về tiếng Anh
c = start({});
type('vaay ⌫j ');
expect('typing on after that backspace adds the tone to the fixed word', c.text, 'vậy ');
c = start({});
type('Vieejt Nam ');
expect('Telex with capital and tone', c.text, 'Việt Nam ');
c = start({});
type('ok  ');
expect('double space period', c.text, 'ok. ');
expect('auto-cap after sentence', String(keyboardController.board.shift), String(Shift.ONCE));
c = start({ inputPattern: 7 });
type('vieejt');
expect('password field passes keys through', c.text, 'vieejt');
c = start({ enterKeyType: 3 });
type('a⏎');
expect('enter on search field sends the action', c.actions.join(','), 'fn3');
c = start({});
type('server ');   // tiếng Anh
c = start({ enterKeyType: 3 });
type('ver⏎');
expect('Enter on a search field sends what is on screen', c.text + '|' + c.actions.join(','), 'ver|fn3');
c = start({});
type('ver⏎');
expect('Enter in a normal field still fixes the word', c.text, 'vẻ\n');
c = start({ enterKeyType: 3 });
toVietnamese();
type('push⏎');
expect('a word already changed on screen is still put back at a search Enter', c.text, 'push');
c = start({});
type('vieejt ');   // về lại tiếng Việt cho các ca sau
c = start({});
toVietnamese();
type('dduowngf');
keyboardController.onSuggestion(0);
expect('suggestion 0 keeps typed keys', c.text, 'dduowngf ');
c = start({});
toVietnamese();
type('dduowngf');
expect('Vietnamese word shown while typing', c.text, 'đường');
type('⌫⌫');
expect('backspace inside a Vietnamese word', c.text, 'đườ');
c = start({});
toVietnamese();
type('ddungs');
c.text = ''; c.cursor = 0; // app xoá ô ngay sau phím (nút gửi của Telegram), thông báo bị bỏ qua
type('ddungs');
expect('field cleared by the app mid-word', c.text, 'đúng');
c = start({});
toVietnamese();
type('vie');
handlers['kd:editorAttributeChanged']({ inputPattern: 0, enterKeyType: 6, isTextPreviewSupported: false });
type('ejt');
expect('the app changing the Enter key mid-word keeps the word', c.text, 'việt');
handlers['kd:editorAttributeChanged']({ inputPattern: 7, enterKeyType: 0, isTextPreviewSupported: false });
type('vieejt');
expect('a change of field type starts over (password)', c.text, 'việtvieejt');
c = start({});
type('server hello');   // tiếng Anh: lõi nhớ "hello"
c.text = ''; c.cursor = 0;
handlers['kd:selectionChange'](12, 12, 0, 0);   // app xoá ô ngay sau phím
type('treen ');
expect('English word dropped when the app empties the field', c.text, 'trên ');
c = start({});
(c as any).getForwardSync = () => '';   // ô nhận phím không đồng bộ: đọc ngay sau khi chèn còn thấy ô trống
type('h');
expect('no second capital when the field read is stale', String(keyboardController.board.shift), String(Shift.OFF));

toChinese();
c = start({ isTextPreviewSupported: true });
type('nihao');
expect('pinyin preview in the field', c.shown, "[ni hao]");
type(' ');
expect('space picks the first candidate', c.shown, '你好');
type('nihao,');
expect('comma commits then full-width comma', c.shown, '你好你好，');
type('women');
keyboardController.onCandidate(0);
expect('tap candidate replaces preview', c.shown, '你好你好，我们');
type('ni');
type('⌫⌫');
expect('backspace clears the whole preview', c.shown, '你好你好，我们');
c = start({ isTextPreviewSupported: false });
type('nihao');
expect('no preview support: field untouched while composing', c.text, '');
expect('no preview support: preedit in the bar', (keyboardController.board as any).preedit, 'ni hao');
type(' ');
expect('no preview support: commit inserts', c.text, '你好');
toVietnamese();
c = start({});
type('vieejt');
expect('back to VI·EN from Chinese', c.text, 'việt');

// --- chạm trên Board (toạ độ vp) ---
const board: any = keyboardController.board;
board.resize(392, 278, 870);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
function keyAt(label: string): any {
  for (const row of board.rows) for (const k of row) if ((k.kind === 0 ? k.label : 'k' + k.kind) === label) return k;
  throw new Error('no key ' + label);
}
const bs0 = () => keyAt('k2');
function tap(label: string, id = 1) { const k = keyAt(label); board.touchDown(id, k.x + k.w / 2, k.y + k.h / 2); board.touchUp(id, k.x + k.w / 2, k.y + k.h / 2); }
(async () => {
  toVietnamese();
  c = start({});
  board.shift = Shift.OFF;
  for (const ch of 'hello') tap(ch);
  expect('tapping keys types', c.text, 'hello');
  const h = keyAt('h'), i = keyAt('i');
  board.touchDown(1, h.x + 5, h.y + 5); board.touchDown(2, i.x + 5, i.y + 5); board.touchUp(1, h.x + 5, h.y + 5); board.touchUp(2, i.x + 5, i.y + 5);
  expect('second finger fires the first key (rollover)', c.text, 'hellohi');
  // trượt sang phím bên rồi quay lại giữa phím đầu: thả ra là phím đang ở dưới ngón tay
  const g = keyAt('g');
  board.touchDown(7, g.x + g.w / 2, g.y + g.h / 2); board.touchMove(7, h.x + h.w / 2, h.y + h.h / 2);
  board.touchMove(7, g.x + g.w / 2 + 2, g.y + g.h / 2); board.touchUp(7, g.x + g.w / 2 + 2, g.y + g.h / 2);
  expect('slide to the next key and back types the key under the finger', c.text, 'hellohig');
  board.touchDown(4, bs0().x + 5, bs0().y + 5); board.touchUp(4, bs0().x + 5, bs0().y + 5);
  const q = keyAt('q');
  board.touchDown(3, q.x + 5, q.y + 5); await sleep(450); board.touchUp(3, q.x + 5, q.y + 5);
  expect('hold top-row key types its number', c.text, 'hellohi1');
  const bs = keyAt('k2');
  board.touchDown(4, bs.x + 5, bs.y + 5); board.touchUp(4, bs.x + 5, bs.y + 5);
  expect('backspace key', c.text, 'hellohi');
  const sh = keyAt('k1');
  board.touchDown(5, sh.x + 5, sh.y + 5); board.touchUp(5, sh.x + 5, sh.y + 5);
  tap('x');
  expect('shift once then a capital', c.text, 'hellohiX');
  expect('shift released after one letter', String(board.shift), String(Shift.OFF));
  // đầu câu Shift đã bật sẵn (tự viết hoa): chạm đúp vẫn phải khoá chữ hoa
  board.shift = Shift.ONCE;
  board.touchDown(5, sh.x + 5, sh.y + 5); board.touchUp(5, sh.x + 5, sh.y + 5);
  board.touchDown(5, sh.x + 5, sh.y + 5); board.touchUp(5, sh.x + 5, sh.y + 5);
  expect('double tap on Shift locks even when auto-capitalize had set it', String(board.shift), String(Shift.LOCK));
  board.touchDown(5, sh.x + 5, sh.y + 5); board.touchUp(5, sh.x + 5, sh.y + 5);
  expect('a tap on Shift leaves caps lock', String(board.shift), String(Shift.OFF));
  // Shift, chữ, Shift gõ nhanh: không phải chạm đúp
  board.touchDown(5, sh.x + 5, sh.y + 5); board.touchUp(5, sh.x + 5, sh.y + 5);
  tap('y');
  board.touchDown(5, sh.x + 5, sh.y + 5); board.touchUp(5, sh.x + 5, sh.y + 5);
  expect('Shift, letter, Shift is not a double tap', String(board.shift), String(Shift.ONCE));
  board.touchDown(4, bs0().x + 5, bs0().y + 5); board.touchUp(4, bs0().x + 5, bs0().y + 5);
  board.shift = Shift.OFF;
  const sp = keyAt('k7');
  board.touchDown(6, sp.x + sp.w / 2, sp.y + 5); for (let d = 2; d <= 50; d += 2) board.touchMove(6, sp.x + sp.w / 2 - d, sp.y + 5); board.touchUp(6, sp.x + sp.w / 2 - 50, sp.y + 5);
  expect('drag on space moves the cursor left', String(c.cursor), String(c.text.length - 3));
  const globe = keyAt('k6');
  board.touchDown(7, globe.x + 5, globe.y + 5); board.touchUp(7, globe.x + 5, globe.y + 5);
  expect('tap globe switches to Chinese', String(mode()), '1');
  board.touchDown(8, globe.x + 5, globe.y + 5); await sleep(350);
  expect('hold globe opens the menu', String(board.menuOpen), 'true');
  const idx = board.menuItems.findIndex((m: any) => m.title === 'Tiếng Việt · English');
  const r = board.menuRects[idx];
  board.touchMove(8, r.l + 20, (r.t + r.b) / 2); board.touchUp(8, r.l + 20, (r.t + r.b) / 2);
  expect('slide to a menu item picks it', String(mode() !== 1) + String(board.menuOpen), 'truefalse');
  board.layout = 0;
  tap('k3');
  expect('?123 opens numbers', String(board.layout), '1');
  tap('1'); tap('k7');
  expect('space returns to letters', String(board.layout) + c.text.slice(c.cursor - 2, c.cursor), '01 ');
  // Pura X Max mở ra (~795 × 562 vp): tách đôi; gập lại (~389 × 569 vp): bàn phím điện thoại, chữ đang gõ giữ nguyên
  const { Board: B } = require('../entry/src/main/ets/ime/Board');
  expect('inner screen height (vp)', String(B.heightFor(795, 562, true)), '244');
  expect('cover screen height (vp)', String(B.heightFor(389, 569, true)), '244');
  // phím 43 vp (máy rộng < 410 vp), khe 11 như bàn phím Apple: 48 + 6 + 4 × 43 + 3 × 11 + 8
  expect('normal phone height (vp)', String(B.heightFor(389, 860, true)), '267');
  expect('wide phone height (vp)', String(B.heightFor(412, 915, true)), '275');
  toVietnamese();
  c = start({});
  type('vie');
  board.resize(795, 244, 562);
  expect('unfolded: split layout', String(board.split), 'true');
  const t2 = keyAt('t'), y2 = keyAt('y');
  expect('t and y on each side of the hinge', String(t2.x + t2.w < board.splitGapL + 0.01 && y2.x > board.splitGapR - 0.01), 'true');
  expect('tap over the hinge is not a key', String(board.hit((board.splitGapL + board.splitGapR) / 2, t2.y + 5)), 'null');
  tap('e'); tap('j'); tap('t');
  expect('typing across the fold keeps the word', c.text, 'việt');
  board.resize(389, 244, 569);
  expect('folded: phone layout', String(board.split), 'false');
  tap('k7');
  expect('space after folding', c.text, 'việt ');
  board.largeSplit = false;
  board.resize(795, 244, 562);
  expect('Wide setting: one block on the inner screen', String(board.split), 'false');
  board.largeSplit = true;

  const kc: any = keyboardController;
  const files = process.env.FILES_DIR as string;
  board.resize(392, 278, 870);
  if (existsSync(files + '/suggest-1000/SuggestEN.bin')) {
    handlers['keyboardShow']();
    for (let i = 0; i < 100 && !(v.suggestReady(true) && v.suggestReady(false)); i++) await sleep(100);
    const toEnglish = async () => { toVietnamese(); c = start({}); type('server '); c = start({}); await sleep(5); };
    await toEnglish();
    type('thi');
    await sleep(5);
    expect('English word: ways to finish it on the bar', String(kc.words.length > 1 && kc.words.some((w: any) => w.text.startsWith('thi') && !w.quoted)), 'true');
    c = start({});
    type('I want to thank ');
    await sleep(5);
    expect('next words after a space', String(kc.words.length > 0 && kc.words.every((w: any) => w.next)), 'true');
    const picked = kc.words[0].text;
    kc.onWord(0);
    expect('tapping a next word inserts it and a space', c.text, `I want to thank ${picked} `);
    const slip = (w: string, off: Record<number, number>) => {
      for (let i = 0; i < w.length; i++) {
        const k = keyAt(w[i]);
        const x = k.x + k.w / 2 + (off[i] ?? 0) * k.w, y = k.y + k.h / 2;
        board.touchDown(1, x, y); board.touchUp(1, x, y);
      }
    };
    await toEnglish();
    type('I ');
    await sleep(5);
    slip('rhonk', { 0: 0.34, 2: -0.34 });
    await sleep(5);
    tap('k7');
    expect('a slipped word is fixed at the space', c.text, 'I think ');
    tap('k2');
    expect('Backspace right after puts the typed word back', c.text, 'I rhonk');
    c = start({ inputPattern: 5 });
    type('thi');
    await sleep(5);
    expect('no suggestions in an email field', String(kc.words.length), '0');
    keyboardController.changeBool('autoCorrect', false);
    keyboardController.changeBool('suggestions', false);
    await toEnglish();
    type('thi');
    await sleep(5);
    expect('suggestions switched off in the keyboard', String(kc.words.length), '0');
    keyboardController.changeBool('autoCorrect', true);
    keyboardController.changeBool('suggestions', true);
  } else console.log('SKIP suggestions: no build/suggest');

  let asked: any = null;
  let panel = false;
  ctx.startAbility = async (w: any) => { asked = w; };
  keyboardController.attachView({ draw: () => {}, showSettings: (show: boolean) => { panel = show; } });
  keyboardController.onPickInput(3);
  expect('ViPi Settings opens inside the keyboard', String(panel) + String(asked), 'truenull');
  handlers['keyboardHide']();
  expect('hiding the keyboard closes the settings', String(panel), 'false');
  handlers['keyboardShow']();
  toVietnamese();
  c = start({});
  security.mode = 0;
  keyboardController.onVoice();
  expect('basic mode: says what voice typing needs', String(board.messageValue.includes('full experience mode')) + kc.dictation.state, 'true0');
  security.mode = 1;
  granted.microphone = false;
  keyboardController.onVoice();
  expect('no microphone permission: the app asks for it', String(asked?.parameters?.microphone) + kc.dictation.state, 'true0');
  granted.microphone = true;
  c = start({ inputPattern: 7 });
  expect('no microphone in a password field', String(board.micValue), '0');
  if (process.env.VIPI_CLIP && existsSync(files + '/speech-1000/vi.tzf')) {
    sound.file = process.env.VIPI_CLIP;
    const until = async (f: () => boolean) => { for (let i = 0; i < 300 && !f(); i++) await sleep(50); };
    const words = () => c.text.trim().split(/\s+/).length;
    c = start({});
    keyboardController.onVoice();
    await until(() => words() > 6);
    expect('voice: words appear while speaking', String(words() > 6) + kc.dictation.state, 'true2');
    await sleep(2500);
    keyboardController.onVoice();
    await until(() => kc.dictation.state === 0);
    const said = c.text;
    console.log('     ', said);
    expect('voice: a finished sentence', String(said.endsWith('.')) + String(said[0] === said[0].toUpperCase()), 'truetrue');
    type(' va');
    keyboardController.onVoice();
    await until(() => c.text.length > said.length + 12);
    const live = c.text;
    type('n');
    expect('voice: a key stops it and keeps the text', String(c.text.startsWith(live.slice(0, -1))) + kc.dictation.state, 'true0');
    expect('voice: goes on mid-sentence with a space and lower case', String(/ va? [a-zà-ỹđ]/.test(c.text.slice(said.length, said.length + 6))), 'true');
    c = start({ enterKeyType: 3 });
    keyboardController.onVoice();
    await until(() => words() > 6);
    await sleep(2500);
    keyboardController.onVoice();
    await until(() => kc.dictation.state === 0);
    expect('voice: no closing full stop in a search field', String(/[a-zà-ỹđ]$/.test(c.text)), 'true');
    keyboardController.onVoice();
    await until(() => kc.dictation.state === 2);
    handlers['keyboardHide']();
    expect('voice: hiding the keyboard stops it', String(kc.dictation.state), '0');
    await sleep(50);
    expect('voice: the microphone is released every time', String(sound.released), '4');
  } else console.log('SKIP voice: no VIPI_CLIP or build/speech');
  await packagedFiles();
  console.log(fails === 0 ? 'ALL PASS' : `${fails} FAILED`);
  process.exit(fails === 0 ? 0 : 1);
})();
