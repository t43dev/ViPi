import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Mode, logError } from './Engine';

/** Cài đặt người dùng (Preferences "vipi"), cùng khoá với bản Android. */
export class Settings {
  modernTone: boolean = false;
  spellCheck: boolean = true;
  restore: boolean = true;
  traditional: boolean = false;
  learn: boolean = true;
  fullWidth: boolean = true;
  haptics: boolean = true;
  autoCap: boolean = true;
  doubleSpace: boolean = true;
  keyPopup: boolean = true;
  suggestions: boolean = true;
  autoCorrect: boolean = true;
  voice: boolean = true;
  /** 'SYSTEM' | 'LIGHT' | 'DARK' */
  theme: string = 'SYSTEM';
  /** Màn lớn (máy gập mở, tablet): 'SPLIT' tách đôi hai bên bản lề, 'WIDE' một khối ở giữa. */
  largeLayout: string = 'SPLIT';
  fuzzy: string[] = [];
  /** Chế độ đang dùng; lần đầu là tiếng Anh, tự nhận diện sẽ sang tiếng Việt khi gõ chữ Việt. */
  mode: Mode = Mode.ENGLISH;
  /** Việt hay Anh lần cuối, để quay lại từ tiếng Trung. */
  latin: Mode = Mode.ENGLISH;
  /** Đã đồng ý chính sách quyền riêng tư (hộp thoại lần mở đầu tiên). */
  privacyAccepted: boolean = false;
}

export const MODERN_TONE = 'modernTone';
export const SPELL_CHECK = 'spellCheck';
export const RESTORE = 'restoreNonVietnamese';
export const TRADITIONAL = 'traditional';
export const LEARN = 'learnWords';
export const FULL_WIDTH = 'fullWidthPunctuation';
export const HAPTICS = 'haptics';
export const AUTO_CAP = 'autoCapitalize';
export const DOUBLE_SPACE = 'doubleSpacePeriod';
export const KEY_POPUP = 'keyPopup';
export const THEME = 'theme';
export const LARGE_LAYOUT = 'largeLayout';
export const FUZZY = 'fuzzy';
export const SUGGESTIONS = 'suggestions';
export const AUTO_CORRECT = 'autoCorrect';
export const VOICE = 'voiceTyping';
export const PRIVACY_ACCEPTED = 'privacyAccepted';
const MODE = 'mode';
const LATIN = 'latin';
const NAME = 'vipi';

/** Bàn phím và app mỗi bên một sandbox: cài đặt gõ nằm ở bàn phím, app chỉ giữ của riêng nó. */
function store(ctx: common.Context): preferences.Preferences {
  return preferences.getPreferencesSync(ctx, { name: NAME } as preferences.Options);
}

function write(ctx: common.Context, key: string, value: preferences.ValueType): void {
  try {
    const p = store(ctx);
    p.putSync(key, value);
    p.flush().catch(() => logError(`cannot save ${key}`));
  } catch (e) {
    logError(`cannot save ${key}: ${JSON.stringify(e)}`);
  }
}

function bool(p: preferences.Preferences, key: string, fallback: boolean): boolean {
  const v = p.getSync(key, fallback);
  return typeof v === 'boolean' ? v : fallback;
}

function num(p: preferences.Preferences, key: string, fallback: number): number {
  const v = p.getSync(key, fallback);
  return typeof v === 'number' ? v : fallback;
}

export function loadSettings(ctx: common.Context): Settings {
  const p = store(ctx);
  const s = new Settings();
  s.modernTone = bool(p, MODERN_TONE, s.modernTone);
  s.spellCheck = bool(p, SPELL_CHECK, s.spellCheck);
  s.restore = bool(p, RESTORE, s.restore);
  s.traditional = bool(p, TRADITIONAL, s.traditional);
  s.learn = bool(p, LEARN, s.learn);
  s.fullWidth = bool(p, FULL_WIDTH, s.fullWidth);
  s.haptics = bool(p, HAPTICS, s.haptics);
  s.autoCap = bool(p, AUTO_CAP, s.autoCap);
  s.doubleSpace = bool(p, DOUBLE_SPACE, s.doubleSpace);
  s.keyPopup = bool(p, KEY_POPUP, s.keyPopup);
  s.suggestions = bool(p, SUGGESTIONS, s.suggestions);
  s.autoCorrect = bool(p, AUTO_CORRECT, s.autoCorrect);
  s.voice = bool(p, VOICE, s.voice);
  const theme = p.getSync(THEME, s.theme);
  s.theme = typeof theme === 'string' ? theme : s.theme;
  const large = p.getSync(LARGE_LAYOUT, s.largeLayout);
  s.largeLayout = large === 'WIDE' ? 'WIDE' : 'SPLIT';
  const fuzzy = p.getSync(FUZZY, [] as string[]);
  s.fuzzy = Array.isArray(fuzzy) ? (fuzzy as string[]) : [];
  s.mode = num(p, MODE, Mode.ENGLISH) as Mode;
  s.latin = num(p, LATIN, Mode.ENGLISH) as Mode;
  s.privacyAccepted = bool(p, PRIVACY_ACCEPTED, false);
  return s;
}

export function saveBool(ctx: common.Context, key: string, value: boolean): void {
  write(ctx, key, value);
}

export function saveString(ctx: common.Context, key: string, value: string): void {
  write(ctx, key, value);
}

export function saveStrings(ctx: common.Context, key: string, value: string[]): void {
  write(ctx, key, value);
}

export function saveMode(ctx: common.Context, mode: Mode): void {
  write(ctx, MODE, mode);
  if (mode !== Mode.CHINESE) {
    write(ctx, LATIN, mode);
  }
}
