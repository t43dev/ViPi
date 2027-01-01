import { audio } from '@kit.AudioKit';
import { common } from '@kit.AbilityKit';
import { dataFile, log, logError, vipi } from '../common/Engine';

export enum VoiceState { IDLE, STARTING, LISTENING, FINISHING }

export interface DictationListener {
  onVoiceState(state: VoiceState): void;
  onVoiceText(fixed: string, open: string): void;
  onVoiceProblem(message: string): void;
}

const LISTENING = 1;
const FINISHED = 2;
const FAILED = 3;
const POLL_MS = 80;
const TAIL_MS = 300;
const QUIET_MS = 30000;

/** Gõ bằng giọng nói: micro đi thẳng vào bộ nhận giọng của lõi (luồng riêng), chữ được hỏi lại đều đặn. */
export class Dictation {
  private readonly listener: DictationListener;
  private stateValue: VoiceState = VoiceState.IDLE;
  private session: number = 0;
  private capturer: audio.AudioCapturer | undefined = undefined;
  private poll: number = -1;
  private quietSince: number = 0;
  private fixed: string = '';
  private open: string = '';

  constructor(listener: DictationListener) {
    this.listener = listener;
  }

  get state(): VoiceState {
    return this.stateValue;
  }

  private set(state: VoiceState): void {
    if (this.stateValue !== state) {
      this.stateValue = state;
      this.listener.onVoiceState(state);
    }
  }

  start(ctx: common.Context, language: string): void {
    if (this.stateValue !== VoiceState.IDLE) {
      return;
    }
    this.session++;
    this.fixed = '';
    this.open = '';
    this.set(VoiceState.STARTING);
    const mine = this.session;
    this.begin(ctx, language, mine).catch((e: Error) => {
      logError(`voice: ${e.message}`);
      this.fail(mine, 'The microphone is not available');
    });
  }

  private async begin(ctx: common.Context, language: string, mine: number): Promise<void> {
    let model = '';
    let vad = '';
    try {
      model = await dataFile(ctx, 'speech', language === 'vi' ? 'vi.tzf' : 'zh.tzf');
      vad = await dataFile(ctx, 'speech', 'silero_vad.onnx');
    } catch (e) {
      logError(`voice: ${(e as Error).message}`);
      this.fail(mine, 'Voice typing could not start');
      return;
    }
    if (mine !== this.session) {
      return;
    }
    vipi.voiceStart(model, vad, language);
    const options: audio.AudioCapturerOptions = {
      streamInfo: {
        samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
      },
      capturerInfo: { source: audio.SourceType.SOURCE_TYPE_VOICE_RECOGNITION, capturerFlags: 0 }
    };
    const capturer = await audio.createAudioCapturer(options);
    if (mine !== this.session) {
      await capturer.release();
      return;
    }
    this.capturer = capturer;
    capturer.on('readData', (sound: ArrayBuffer) => {
      if (mine === this.session) {
        vipi.voicePush(new Uint8Array(sound));
      }
    });
    capturer.on('audioInterrupt', () => {
      if (mine === this.session) {
        this.stop();
      }
    });
    await capturer.start();
    if (mine !== this.session) {
      return;
    }
    this.set(VoiceState.LISTENING);
    this.quietSince = Date.now();
    this.poll = setInterval(() => this.look(mine), POLL_MS);
  }

  private look(mine: number): void {
    if (mine !== this.session) {
      return;
    }
    const h = vipi.voicePoll();
    if (h.state === FAILED) {
      this.fail(mine, 'Voice typing could not start');
      return;
    }
    if (h.state === FINISHED) {
      this.listener.onVoiceText(h.fixed, '');
      this.end();
      return;
    }
    if (h.state === LISTENING && (h.fixed !== this.fixed || h.open !== this.open)) {
      this.fixed = h.fixed;
      this.open = h.open;
      this.quietSince = Date.now();
      this.listener.onVoiceText(h.fixed, h.open);
    }
    if (this.stateValue === VoiceState.LISTENING && Date.now() - this.quietSince > QUIET_MS) {
      this.stop();
    }
  }

  stop(): void {
    if (this.stateValue !== VoiceState.LISTENING) {
      this.cancel();
      return;
    }
    this.set(VoiceState.FINISHING);
    const mine = this.session;
    const stopped = Date.now();
    setTimeout(() => {
      if (mine === this.session) {
        this.closeMicrophone();
        vipi.voiceFinish();
        log(`voice: microphone closed ${Date.now() - stopped} ms after Stop`);
      }
    }, TAIL_MS);
  }

  cancel(): void {
    if (this.stateValue !== VoiceState.IDLE) {
      vipi.voiceCancel();
      this.end();
    }
  }

  private fail(mine: number, message: string): void {
    if (mine !== this.session) {
      return;
    }
    vipi.voiceCancel();
    this.end();
    this.listener.onVoiceProblem(message);
  }

  private end(): void {
    this.session++;
    if (this.poll >= 0) {
      clearInterval(this.poll);
      this.poll = -1;
    }
    this.closeMicrophone();
    this.set(VoiceState.IDLE);
  }

  private closeMicrophone(): void {
    const capturer = this.capturer;
    this.capturer = undefined;
    if (capturer !== undefined) {
      capturer.release().catch((e: Error) => logError(`voice: release ${e.message}`));
    }
  }
}
