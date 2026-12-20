type Scene = 'off' | 'lobby' | 'game'
type Sfx = 'danger' | 'winner' | 'loser' | 'tie' | 'last-round' | 'kicked' | 'ready' | 'all-ready' | 'vote-passed'

let context: AudioContext | null = null
let masterSfx: GainNode | null = null
let sfxCompressor: DynamicsCompressorNode | null = null
let sfxMakeup: GainNode | null = null
let scene: Scene = 'off'
let musicLevel = 0.20
let sfxLevel = 0.20
let unlocked = false
let lobbyTrack: HTMLAudioElement | null = null
let gameTrack: HTMLAudioElement | null = null
let fadeTimer: number | null = null

function ensureContext(): AudioContext | null {
  if (typeof window === 'undefined') return null
  const AudioContextClass = window.AudioContext || (window as any).webkitAudioContext
  if (!AudioContextClass) return null
  if (!context) {
    context = new AudioContextClass()
    masterSfx = context.createGain()
    masterSfx.gain.value = sfxLevel

    // Sound effects were previously mixed at very low peak levels. Boost their
    // signal before a gentle compressor so they remain clear over the music
    // without producing harsh digital clipping on multi-note cues.
    sfxCompressor = context.createDynamicsCompressor()
    sfxCompressor.threshold.setValueAtTime(-18, context.currentTime)
    sfxCompressor.knee.setValueAtTime(12, context.currentTime)
    sfxCompressor.ratio.setValueAtTime(4, context.currentTime)
    sfxCompressor.attack.setValueAtTime(0.004, context.currentTime)
    sfxCompressor.release.setValueAtTime(0.18, context.currentTime)

    sfxMakeup = context.createGain()
    sfxMakeup.gain.value = 1.35
    masterSfx.connect(sfxCompressor)
    sfxCompressor.connect(sfxMakeup)
    sfxMakeup.connect(context.destination)
  }
  return context
}

function ensureMusicTracks() {
  if (typeof window === 'undefined' || typeof Audio === 'undefined') return
  if (!lobbyTrack) {
    lobbyTrack = new Audio('/audio/waiting-room.wav')
    lobbyTrack.loop = true
    lobbyTrack.preload = 'auto'
    lobbyTrack.volume = 0
  }
  if (!gameTrack) {
    gameTrack = new Audio('/audio/gameplay.wav')
    gameTrack.loop = true
    gameTrack.preload = 'auto'
    gameTrack.volume = 0
  }
}

function stopFade() {
  if (fadeTimer !== null && typeof window !== 'undefined') {
    window.clearInterval(fadeTimer)
  }
  fadeTimer = null
}

function stopMusicImmediately() {
  stopFade()
  ensureMusicTracks()
  for (const track of [lobbyTrack, gameTrack]) {
    if (!track) continue
    track.volume = 0
    track.pause()
  }
}

function startActiveMusicImmediately() {
  ensureMusicTracks()
  if (!unlocked || musicLevel <= 0) {
    stopMusicImmediately()
    return
  }
  const activeTrack = scene === 'lobby' ? lobbyTrack : scene === 'game' ? gameTrack : null
  for (const track of [lobbyTrack, gameTrack]) {
    if (!track) continue
    if (track === activeTrack) {
      track.volume = musicLevel
      if (track.paused) {
        void track.play().catch(() => {
          // The browser may still require a fresh user gesture.
        })
      }
    } else {
      track.volume = 0
      track.pause()
      track.currentTime = 0
    }
  }
}

function fadeTo(nextScene: Scene) {
  ensureMusicTracks()
  if (!lobbyTrack || !gameTrack) return
  stopFade()

  if (!unlocked || musicLevel <= 0 || nextScene === 'off') {
    stopMusicImmediately()
    return
  }

  const target = nextScene === 'lobby' ? lobbyTrack : gameTrack
  const tracks = [lobbyTrack, gameTrack]
  const starts = tracks.map(track => track.volume)
  const targets = tracks.map(track => track === target ? musicLevel : 0)
  const duration = 1100
  const startedAt = Date.now()

  if (target.paused) {
    void target.play().catch(() => {
      // Playback can be blocked until the browser registers a user gesture.
    })
  }

  fadeTimer = window.setInterval(() => {
    const progress = Math.min(1, (Date.now() - startedAt) / duration)
    tracks.forEach((track, index) => {
      track.volume = Math.max(0, Math.min(1, starts[index] + (targets[index] - starts[index]) * progress))
    })
    if (progress >= 1) {
      stopFade()
      tracks.forEach(track => {
        if (track !== target) {
          track.pause()
          track.currentTime = 0
        }
      })
    }
  }, 40)
}

export function unlockAudio() {
  const ctx = ensureContext()
  if (!ctx) return
  unlocked = true
  if (ctx.state === 'suspended') void ctx.resume()
  startActiveMusicImmediately()
}

export function configureAudio(music: number, sfx: number) {
  musicLevel = Math.max(0, Math.min(1, music))
  sfxLevel = Math.max(0, Math.min(1, sfx))

  const ctx = ensureContext()
  if (masterSfx && ctx) {
    // Apply immediately: the global mute control should not fade or lag.
    masterSfx.gain.cancelScheduledValues(ctx.currentTime)
    masterSfx.gain.setValueAtTime(sfxLevel, ctx.currentTime)
  }

  // Music slider and master mute changes are immediate. Scene-to-scene
  // transitions still use a short crossfade in setAmbientScene().
  if (musicLevel <= 0) stopMusicImmediately()
  else if (unlocked) startActiveMusicImmediately()
}

export function setAmbientScene(nextScene: Scene) {
  if (scene === nextScene) return
  scene = nextScene
  if (unlocked) fadeTo(nextScene)
}

function tone(frequency: number, start: number, duration: number, type: OscillatorType, volume: number, slideTo?: number) {
  if (!context || !masterSfx) return
  const oscillator = context.createOscillator()
  const gain = context.createGain()
  oscillator.type = type
  oscillator.frequency.setValueAtTime(frequency, start)
  if (slideTo) oscillator.frequency.exponentialRampToValueAtTime(Math.max(20, slideTo), start + duration)
  gain.gain.setValueAtTime(0.0001, start)
  const boostedVolume = Math.min(0.90, volume * 4)
  gain.gain.exponentialRampToValueAtTime(Math.max(0.0002, boostedVolume), start + Math.min(0.025, duration * 0.25))
  gain.gain.exponentialRampToValueAtTime(0.0001, start + duration)
  oscillator.connect(gain)
  gain.connect(masterSfx)
  oscillator.start(start)
  oscillator.stop(start + duration + 0.03)
}

export function playSfx(effect: Sfx) {
  const ctx = ensureContext()
  if (!ctx || !unlocked || !masterSfx || sfxLevel <= 0) return
  // Do not schedule oscillators against a frozen AudioContext clock. This can
  // happen after browser tab suspension or when audio is first unlocked.
  if (ctx.state !== 'running') {
    void ctx.resume().then(() => {
      if (unlocked && sfxLevel > 0) playSfx(effect)
    }).catch(() => {
      // The browser will allow playback after the next user gesture.
    })
    return
  }
  const now = ctx.currentTime + 0.015
  const note = (f: number, delay: number, length: number, type: OscillatorType = 'sine', volume = 0.12, end?: number) =>
    tone(f, now + delay, length, type, volume, end)
  switch (effect) {
    case 'danger':
      note(660,0,0.12,'triangle',0.10,430); note(520,0.16,0.13,'triangle',0.11,360); note(390,0.34,0.20,'sawtooth',0.07,260)
      break
    case 'winner':
      // Bright, celebratory brass-like fanfare using layered sawtooth and
      // triangle harmonics rather than the previous soft sine-only chime.
      note(523.25,0,0.30,'sawtooth',0.13)
      note(523.25,0,0.30,'triangle',0.09)
      note(659.25,0.18,0.30,'sawtooth',0.14)
      note(659.25,0.18,0.30,'triangle',0.09)
      note(783.99,0.38,0.42,'sawtooth',0.15)
      note(783.99,0.38,0.42,'triangle',0.10)
      note(1046.5,0.64,0.62,'sawtooth',0.14)
      note(1046.5,0.64,0.62,'triangle',0.10)
      break
    case 'loser':
      note(392,0,0.28,'triangle',0.12,330); note(311.13,0.22,0.32,'triangle',0.12,261.63); note(196,0.48,0.48,'sine',0.10,146.83)
      break
    case 'tie':
      note(440,0,0.28,'sine',0.13); note(554.37,0.18,0.28,'sine',0.13); note(440,0.40,0.32,'sine',0.13); note(554.37,0.58,0.36,'sine',0.13)
      break
    case 'last-round':
      note(392,0,0.13,'triangle',0.11); note(523.25,0.12,0.16,'triangle',0.12); note(659.25,0.25,0.28,'sine',0.12)
      break
    case 'kicked':
      note(330,0,0.18,'square',0.09,240); note(220,0.17,0.34,'triangle',0.12,110)
      break
    case 'ready':
      note(587.33,0,0.13,'sine',0.11); note(783.99,0.12,0.22,'sine',0.13)
      break
    case 'all-ready':
      // A slightly fuller, reassuring three-note confirmation for the host.
      note(523.25,0,0.20,'sine',0.16)
      note(659.25,0.13,0.24,'sine',0.17)
      note(783.99,0.28,0.38,'triangle',0.18)
      break
    case 'vote-passed':
      // A distinct rising brass-style confirmation that the final-round vote passed.
      note(587.33,0,0.24,'sawtooth',0.13)
      note(739.99,0.16,0.27,'sawtooth',0.14)
      note(880,0.34,0.42,'sawtooth',0.16)
      note(880,0.34,0.42,'triangle',0.10)
      break
  }
}
