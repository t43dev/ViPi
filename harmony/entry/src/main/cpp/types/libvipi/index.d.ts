// libvipi.so: lõi ViPi (Rust) qua NAPI, xem harmony/native/src/lib.rs. Tên hàm/trường là camelCase của bản Rust.

/** Việc phải làm sau một phím, cùng trạng thái mới của lõi. */
export interface Outcome {
  /** false: phím đi thẳng tới ô nhập như bàn phím thường. */
  handled: boolean;
  /** Có edit: xoá `backspaces` ký tự trước con trỏ rồi chèn `insert`. */
  hasEdit: boolean;
  backspaces: number;
  insert: string;
  wholeWord: boolean;
  /** Sau edit, gửi lại phím gốc. */
  repostKey: boolean;
  /** Chế độ mới nếu tự đổi Anh/Việt vừa đổi, -1 nếu không. */
  switchedTo: number;
  /** 0 Việt, 1 Trung, 2 Anh. */
  mode: number;
  word: string;
  keys: string;
  preedit: string;
  composingChinese: boolean;
  candidates: string[];
}

export interface FuzzyOption {
  id: string;
  label: string;
}

/** Nạp dữ liệu; "" nếu được, hoặc lời báo lỗi. */
export const open: (dir: string) => string;
export const isOpen: () => boolean;
export const handleKey: (kind: number, text: string) => Outcome;
export const selectCandidate: (index: number) => Outcome;
export const state: () => Outcome;
export const cancel: () => void;
export const setMode: (mode: number) => void;
export const pauseAutoSwitch: () => void;
export const configure: (modernTone: boolean, spellCheck: boolean, restore: boolean, fullWidth: boolean,
  traditional: boolean, learn: boolean, learnFile: string, fuzzy: string[]) => void;
export const clearLearned: () => void;
export const learnedCount: () => number;
export const fuzzyOptions: () => FuzzyOption[];

/** Gợi ý từ, tự sửa lỗi gõ, vùng chạm theo câu (ViPiSuggest của lõi). Gọi trước suggestOpen thì không làm gì. */
export interface TouchRect {
  index: number;
  /** 'a'…'z', 'space', 'backspace', 'shift' */
  kind: string;
  row: number;
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface Cell {
  text: string;
  /** từ đúng như đã gõ: chạm vào thì giữ nguyên nó */
  quoted: boolean;
  /** chữ mà dấu cách sẽ đưa vào */
  highlighted: boolean;
  /** từ tiếp theo: chèn mà không xoá gì */
  next: boolean;
}

export const suggestOpen: (dir: string) => void;
/** Ở luồng nền: đọc mô hình của một thứ tiếng; true khi sẵn sàng. */
export const suggestWarm: (vietnamese: boolean) => Promise<boolean>;
export const suggestReady: (vietnamese: boolean) => boolean;
export const suggestHide: () => void;
export const suggestOptions: (suggestions: boolean, autoCorrect: boolean) => void;
export const suggestKeys: (keys: TouchRect[]) => void;
export const suggestPick: (x: number, y: number, index: number) => number;
export const suggestLetter: (letter: string, x: number, y: number) => void;
export const suggestBackspace: () => void;
export const suggestEndWord: () => void;
export const suggestForgetCorrection: () => void;
export const suggestInvalidate: () => void;
export const suggestUpdate: (context: string, english: boolean, keys: string, capitalize: boolean) => Cell[];
export const suggestIsCurrent: (context: string) => boolean;
export const suggestShown: () => string;
/** '' = không có gì để sửa */
export const suggestCorrection: () => string;
export const suggestDidCorrect: (typed: string, inserted: string) => void;
/** Từ đã gõ cần trả lại; '' = không hoàn tác */
export const suggestUndo: (context: string) => string;
export const suggestKeep: () => void;

/** Chép một file từ gói app (getRawFdSync) ra `path` ở luồng nền; '' hoặc lời báo lỗi. */
export const extract: (fd: number, offset: number, length: number, path: string) => Promise<string>;

export interface Heard {
  /** 0 đang nạp, 1 đang nghe, 2 xong, 3 hỏng */
  state: number;
  fixed: string;
  open: string;
}

/** Nhận giọng nói ở luồng riêng; sound: PCM 16 bit, 16 kHz, một kênh. */
export const voiceStart: (model: string, vad: string, language: string) => void;
export const voicePush: (sound: Uint8Array) => void;
export const voiceFinish: () => void;
export const voiceCancel: () => void;
export const voicePoll: () => Heard;
