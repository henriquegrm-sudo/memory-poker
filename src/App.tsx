import { useMemo, useState } from 'react'
import { supabase, isSupabaseConfigured } from './lib/supabase'
import { Crown, Copy, Plus, DoorOpen, Shield, Users, Spade, Volume2, VolumeX } from 'lucide-react'

type Suit = '♠' | '♥' | '♦' | '♣'
type Card = { rank: string; suit: Suit; red: boolean; id: string }
const ranks = ['A','K','Q','J','10','9','8','7','6','5','4','3','2']
const suits: Suit[] = ['♠','♥','♦','♣']
const deck: Card[] = suits.flatMap(suit => ranks.map(rank => ({ rank, suit, red: suit === '♥' || suit === '♦', id: `${rank}${suit}` })))
const shuffle = <T,>(arr: T[]) => [...arr].sort(() => Math.random() - .5)
const avatars = ['🦊','🦉','🐺','🦁','🐈‍⬛','🦅','🐻','🐉']

export default function App() {
  const [name, setName] = useState('Player')
  const [avatar, setAvatar] = useState('🦊')
  const [roomCode, setRoomCode] = useState('')
  const [room, setRoom] = useState(false)
  const [host, setHost] = useState(true)
  const [rounds, setRounds] = useState('10')
  const [password, setPassword] = useState('')
  const [phase, setPhase] = useState<'lobby'|'memorize'|'select'|'reveal'>('lobby')
  const [board, setBoard] = useState<Card[]>([])
  const [shared, setShared] = useState<Card[]>([])
  const [selected, setSelected] = useState<string[]>([])
  const [sound, setSound] = useState(true)
  const [seconds, setSeconds] = useState(20)
  const [notice, setNotice] = useState('Create a room or join your friends.')
  const demoPlayers = useMemo(() => [{name, avatar, points:0, you:true},{name:'MysteriousFox',avatar:'🦉',points:2},{name:'RiverKing',avatar:'🐺',points:1}], [name,avatar])

  function createRoom() {
    setRoomCode(Math.random().toString(36).slice(2,7).toUpperCase())
    setRoom(true); setHost(true); setNotice('Room created. Share the code with your friends.')
  }
  function joinRoom() {
    if (!roomCode.trim()) return setNotice('Enter a room code first.')
    setRoom(true); setHost(false); setNotice('Demo room joined. Connect Supabase to enable real multiplayer.')
  }
  function startRound() {
    const cards = shuffle(deck).slice(0,16)
    setBoard(cards); setShared(shuffle(deck.filter(c => !cards.some(b => b.id === c.id))).slice(0,3))
    setSelected([]); setSeconds(20); setPhase('memorize')
    setNotice('Memorize the board. The cards will turn over shortly.')
  }
  function choose(id: string) {
    if (phase !== 'select') return
    setSelected(old => old.includes(id) ? old.filter(x => x !== id) : old.length < 2 ? [...old,id] : [old[1],id])
  }
  function reveal() { setPhase('reveal'); setNotice('Selections revealed. This local preview does not calculate multiplayer results yet.') }

  return <main className="app-shell">
    <header className="topbar">
      <a className="brand" href="#"><span className="brand-mark"><Spade size={21}/></span><span>MEMORY <b>POKER</b></span></a>
      <div className="top-actions"><span className="online-dot"/> PRIVATE TABLES <button className="icon-button" onClick={()=>setSound(!sound)} aria-label="Toggle sound">{sound?<Volume2 size={18}/>:<VolumeX size={18}/>}</button></div>
    </header>
    {!room ? <section className="home">
      <div className="eyebrow">THE PRIVATE MEMORY CLUB</div>
      <h1>Remember what<br/><em>they forgot.</em></h1>
      <p className="intro">A game of memory, poker instinct and nerve. Gather your people around a private table.</p>
      <div className="entry-grid">
        <section className="panel profile-panel">
          <div className="panel-label">YOUR PLAYER</div>
          <label>Display name<input value={name} maxLength={18} onChange={e=>setName(e.target.value)}/></label>
          <div className="panel-label avatar-label">CHOOSE AN AVATAR</div>
          <div className="avatars">{avatars.map(a=><button key={a} className={avatar===a?'avatar active':'avatar'} onClick={()=>setAvatar(a)}>{a}</button>)}</div>
        </section>
        <section className="panel room-panel">
          <div className="panel-label">START PLAYING</div>
          <button className="primary-button" onClick={createRoom}><Plus size={17}/> Create a private room</button>
          <div className="or"><span/> OR <span/></div>
          <label>Room code<input placeholder="e.g. K7P2Q" value={roomCode} onChange={e=>setRoomCode(e.target.value.toUpperCase())}/></label>
          <label>Room password <span className="optional">OPTIONAL</span><input type="password" placeholder="If the host set one" value={password} onChange={e=>setPassword(e.target.value)}/></label>
          <button className="secondary-button" onClick={joinRoom}><DoorOpen size={17}/> Join room</button>
        </section>
      </div>
      <div className="footnote"><Shield size={14}/> Private rooms · 2–8 players · No entry fee, ever</div>
    </section> : <section className="table-view">
      <div className="table-heading"><div><div className="eyebrow">PRIVATE TABLE</div><h2>Room <em>{roomCode}</em></h2></div><button className="secondary-button small" onClick={()=>{navigator.clipboard?.writeText(roomCode);setNotice('Room code copied.')}}><Copy size={15}/> Copy invite code</button></div>
      <div className="notice">{notice}</div>
      <div className="game-layout">
        <section className="felt">
          <div className="felt-top"><span className="eyebrow">{phase==='lobby'?'WAITING ROOM':phase==='memorize'?'MEMORIZE THE BOARD':phase==='select'?'MAKE YOUR SELECTION':'THE REVEAL'}</span><span className="timer">{phase==='memorize'?'00:20':phase==='select'?'00:30':phase==='reveal'?'REVEAL':'—'}</span></div>
          {phase==='lobby' ? <div className="waiting"><div className="waiting-icon"><Spade size={34}/></div><h3>The table is yours.</h3><p>Invite your friends and get ready to play.</p>{host&&<label className="round-setting">MATCH LENGTH <select value={rounds} onChange={e=>setRounds(e.target.value)}>{['5','10','15','30','Unlimited'].map(x=><option key={x}>{x}</option>)}</select></label>}<button className="primary-button start-button" onClick={startRound}>Start preview round <span>→</span></button></div>
          : <><div className="shared-row"><span className="eyebrow">SHARED CARDS</span><div className="cards">{shared.map(c=><PlayingCard key={c.id} card={c}/>)}</div></div>
            <div className="board-grid">{board.map(c=><button key={c.id} className={`board-card ${phase==='memorize'?'face-up':'face-down'} ${selected.includes(c.id)?'chosen':''}`} onClick={()=>choose(c.id)}>{phase==='memorize'||phase==='reveal'||selected.includes(c.id)?<PlayingCard card={c}/>:<span className="card-back">✦</span>}</button>)}</div>
            <div className="game-controls"><span>{phase==='memorize'?'Study every position.':phase==='select'?`${selected.length}/2 cards selected`:'Cards revealed'}</span>{phase==='memorize'?<button className="primary-button" onClick={()=>{setPhase('select');setNotice('Select two cards. In the connected game, this phase is timed for 30 seconds.')}}>Begin selection →</button>:phase==='select'?<button className="primary-button" disabled={selected.length!==2} onClick={reveal}>Lock selection</button>:<button className="primary-button" onClick={()=>{setPhase('lobby');setNotice('Preview round complete.')}}>Back to room</button>}</div></>}
        </section>
        <aside className="players-panel"><div className="panel-label"><Users size={14}/> PLAYERS · {demoPlayers.length}/8</div>{demoPlayers.map((p,i)=><div className="player-row" key={p.name}><span className="player-avatar">{p.avatar}</span><span className="player-name">{p.name}{p.you&&<small>YOU</small>}</span><b>{p.points}</b>{i===0&&<Crown size={15} className="crown"/>}</div>)}<div className="players-note">Waiting for friends to join…</div><button className="text-button" onClick={()=>{setRoom(false);setPhase('lobby')}}>Leave room</button></aside>
      </div>
      <p className="demo-warning">Preview interface · Real rooms, synchronized timers, authentication and secure multiplayer are enabled after backend setup.</p>
    </section>}
    <footer><span>MEMORY POKER © 2026</span><span>PLAY SHARP. TRUST YOUR MEMORY.</span></footer>
  </main>
}
function PlayingCard({card}:{card:Card}) { return <span className={`playing-card ${card.red?'red':''}`}><span>{card.rank}</span><strong>{card.suit}</strong></span> }
