import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { supabase } from './lib/supabase'
import { Crown, Copy, Plus, DoorOpen, Shield, Users, Spade, Volume2, VolumeX, Check, LogOut, RefreshCw } from 'lucide-react'

type Suit = '♠' | '♥' | '♦' | '♣'
type Card = { rank: string; suit: Suit; red: boolean; id: string }
type Player = { user_id: string; display_name: string; avatar: string; points: number; is_ready: boolean; is_connected: boolean }
type Room = { id: string; code: string; host_id: string; round_limit: number; current_round: number; phase: 'lobby'|'memorize'|'select'|'reveal'|'finished'; phase_ends_at: string|null; status: string }
type Round = { id: string; round_number: number; board: Card[]; shared_cards: Card[]; result: { selections?: {user_id:string;positions:number[]}[] }|null }
const avatars = ['🦊','🦉','🐺','🦁','🐈‍⬛','🦅','🐻','🐉']
const errText = (e: any) => e?.message || 'Something went wrong. Please try again.'

export default function App() {
  const [name,setName] = useState('Player')
  const [avatar,setAvatar] = useState('🦊')
  const [roomCode,setRoomCode] = useState('')
  const [password,setPassword] = useState('')
  const [rounds,setRounds] = useState('10')
  const [roomId,setRoomId] = useState<string|null>(()=>localStorage.getItem('mp-room-id'))
  const [userId,setUserId] = useState<string|null>(null)
  const [room,setRoom] = useState<Room|null>(null)
  const [players,setPlayers] = useState<Player[]>([])
  const [round,setRound] = useState<Round|null>(null)
  const [selected,setSelected] = useState<number[]>([])
  const [locked,setLocked] = useState(false)
  const hoverSentAt = useRef(0)
  const [lastHovered,setLastHovered] = useState<number|null>(null)
  const [seconds,setSeconds] = useState(0)
  const [sound,setSound] = useState(true)
  const [busy,setBusy] = useState(false)
  const [notice,setNotice] = useState('Create a room or join your friends.')
  const [error,setError] = useState('')
  const isHost = !!room && room.host_id===userId
  const myPlayer = players.find(p=>p.user_id===userId)
  const mySelection = round?.result?.selections?.find(s=>s.user_id===userId)?.positions ?? []

  const ensureAuth = useCallback(async () => {
    if (!supabase) throw new Error('Supabase is not configured. Check your local .env.local file or Netlify environment variables.')
    const {data:{session},error:sessionError}=await supabase.auth.getSession()
    if(sessionError) throw sessionError
    if(session?.user){setUserId(session.user.id);return session.user.id}
    const {data,error:authError}=await supabase.auth.signInAnonymously()
    if(authError) throw new Error(authError.message.includes('Anonymous') ? 'Anonymous sign-ins are not enabled yet. In Supabase, open Authentication → Providers → Anonymous Sign-Ins and enable it.' : authError.message)
    if(!data.user) throw new Error('Could not create a temporary player session.')
    setUserId(data.user.id);return data.user.id
  },[])

  const refresh = useCallback(async (id:string) => {
    if(!supabase) return
    const [r,p]=await Promise.all([
      supabase.from('rooms').select('*').eq('id',id).maybeSingle(),
      supabase.from('room_players').select('*').eq('room_id',id).order('joined_at')
    ])
    if(r.error) throw r.error
    if(p.error) throw p.error
    if(!r.data){setRoomId(null);setRoom(null);setPlayers([]);setRound(null);localStorage.removeItem('mp-room-id');return}
    setRoom(r.data as Room);setPlayers((p.data||[]) as Player[])
    const {data:rd,error:re}=await supabase.from('rounds').select('*').eq('room_id',id).order('round_number',{ascending:false}).limit(1).maybeSingle()
    if(re) throw re
    setRound(rd as Round|null)
    if(rd && userId){
      const {data:own,error:oe}=await supabase.from('player_selections').select('selected_positions,last_hovered_position,submitted_at').eq('round_id',rd.id).eq('user_id',userId).maybeSingle()
      if(oe) throw oe
      if(own){setSelected(own.selected_positions||[]);setLastHovered(own.last_hovered_position??null);setLocked(!!own.submitted_at)}
      else {setSelected([]);setLocked(false)}
    }
  },[userId])

  useEffect(()=>{ if(!supabase)return; supabase.auth.getSession().then(({data})=>{if(data.session?.user)setUserId(data.session.user.id)}) },[])
  useEffect(()=>{
    const client = supabase
    if(!roomId || !client)return
    let alive=true
    refresh(roomId).catch(e=>setError(errText(e)))
    const channel=client.channel('memory-poker-'+roomId)
      .on('postgres_changes',{event:'*',schema:'public',table:'rooms',filter:`id=eq.${roomId}`},()=>{if(alive)refresh(roomId).catch(e=>setError(errText(e)))})
      .on('postgres_changes',{event:'*',schema:'public',table:'room_players',filter:`room_id=eq.${roomId}`},()=>{if(alive)refresh(roomId).catch(e=>setError(errText(e)))})
      .on('postgres_changes',{event:'*',schema:'public',table:'rounds',filter:`room_id=eq.${roomId}`},()=>{if(alive)refresh(roomId).catch(e=>setError(errText(e)))})
      .subscribe()
    const poll=window.setInterval(()=>{if(alive)refresh(roomId).catch(()=>{})},1800)
    return()=>{alive=false;window.clearInterval(poll);void client.removeChannel(channel)}
  },[roomId,refresh])

  useEffect(()=>{
    const client = supabase
    const deadline = room?.phase_ends_at
    if(!deadline || !['memorize','select','reveal'].includes(room.phase)||!client||!roomId)return
    let inFlight=false
    let lastAttempt=0
    const tick=()=>{
      const left=Math.max(0,Math.ceil((new Date(deadline).getTime()-Date.now())/1000))
      setSeconds(left)
      // Retry until the server confirms the phase transition. A browser clock can
      // reach zero slightly before the database clock, in which case the RPC
      // legitimately does nothing and must be tried again.
      if(left===0 && !inFlight && Date.now()-lastAttempt>=800){
        inFlight=true
        lastAttempt=Date.now()
        void (async()=>{
          try{
            const {error:phaseError}=await client.rpc('advance_room_phase',{p_room_id:roomId})
            if(phaseError) throw phaseError
            await refresh(roomId)
          }catch(e){
            setError(errText(e))
          }finally{
            inFlight=false
          }
        })()
      }
    }
    tick()
    const timer=window.setInterval(tick,200)
    return()=>window.clearInterval(timer)
  },[room?.phase,room?.phase_ends_at,roomId,refresh])

  useEffect(()=>{
    if(!roomId||!supabase||!userId)return
    const beat=()=>{supabase!.rpc('heartbeat_room',{p_room_id:roomId}).then(({error:e})=>{if(e&&e.message.includes('not in this room')){setError('Your room membership has ended. Please join again.')}})}
    beat();const id=window.setInterval(beat,5000)
    return()=>window.clearInterval(id)
  },[roomId,userId])

  useEffect(()=>{if(room?.phase!=='select'){setSelected([]);setLocked(false)}},[room?.phase,round?.id])

  async function createRoom(){
    setBusy(true);setError('')
    try{const uid=await ensureAuth();const {data,error:e}=await supabase!.rpc('create_room',{p_display_name:name.trim()||'Player',p_avatar:avatar,p_round_limit:rounds==='Unlimited'?100:Number(rounds),p_password:password||null});if(e)throw e
      setUserId(uid);setRoomId(data);localStorage.setItem('mp-room-id',data);setNotice('Your table is ready. Share the room code with your friends.');await refresh(data)
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }
  async function joinRoom(){
    if(!roomCode.trim()){setError('Enter a room code first.');return}
    setBusy(true);setError('')
    try{const uid=await ensureAuth();const {data,error:e}=await supabase!.rpc('join_room',{p_code:roomCode.trim(),p_display_name:name.trim()||'Player',p_avatar:avatar,p_password:password||null});if(e)throw e
      setUserId(uid);setRoomId(data);localStorage.setItem('mp-room-id',data);setNotice('You joined the table. Get ready when everyone is here.');await refresh(data)
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }
  async function ready(){if(!roomId)return;setBusy(true);setError('');try{const {error:e}=await supabase!.rpc('set_player_ready',{p_room_id:roomId,p_ready:!myPlayer?.is_ready});if(e)throw e;await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function startRound(){if(!roomId)return;setBusy(true);setError('');try{const {error:e}=await supabase!.rpc('start_memory_round',{p_room_id:roomId});if(e)throw e;await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function lockIn(){if(!roomId||selected.length!==2)return;setBusy(true);setError('');try{const {error:e}=await supabase!.rpc('submit_selection',{p_room_id:roomId,p_positions:selected,p_last_hovered:lastHovered,p_lock:true});if(e)throw e;setLocked(true);setNotice('Selections locked. Waiting for the other players…');await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function persistDraft(positions:number[],hover:number|null){
    if(!roomId||!supabase)return
    const {error:e}=await supabase.rpc('submit_selection',{p_room_id:roomId,p_positions:positions,p_last_hovered:hover,p_lock:false})
    if(e) setError(errText(e))
  }
  function choosePosition(pos:number){
    if(phase!=='select'||locked)return
    setLastHovered(pos)
    const next=selected.includes(pos)?selected.filter(x=>x!==pos):selected.length<2?[...selected,pos]:[selected[1],pos]
    setSelected(next)
    void persistDraft(next,pos)
  }
  function hoverPosition(pos:number){
    setLastHovered(pos)
    const now=Date.now()
    if(now-hoverSentAt.current>650 && phase==='select' && !locked){
      hoverSentAt.current=now
      void persistDraft(selected,pos)
    }
  }
  async function leave(){if(!roomId)return;setBusy(true);try{await supabase!.rpc('leave_room',{p_room_id:roomId});localStorage.removeItem('mp-room-id');setRoomId(null);setRoom(null);setPlayers([]);setRound(null);setNotice('You left the room.')}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function nextRound(){if(!roomId)return;await startRound()}

  const phase=room?.phase??'lobby'
  
  const allReady=players.length>=2&&players.every(p=>p.is_ready&&p.is_connected)
  const revealedPositions=useMemo(()=>new Set((round?.result?.selections||[]).flatMap(s=>s.positions)),[round?.result])
  const playerSelections=round?.result?.selections||[]
  const countdownLabel=seconds.toString().padStart(2,'0')
  const timerUrgent=seconds<=5

  return <main className="app-shell">
    <header className="topbar"><a className="brand" href="#"><span className="brand-mark"><Spade size={21}/></span><span>MEMORY <b>POKER</b></span></a><div className="top-actions"><span className="online-dot"/> LIVE TABLES <button className="icon-button" onClick={()=>setSound(!sound)} aria-label="Toggle sound">{sound?<Volume2 size={18}/>:<VolumeX size={18}/>}</button></div></header>
    {!room ? <section className="home"><div className="eyebrow">THE PRIVATE MEMORY CLUB</div><h1>Remember what<br/><em>they forgot.</em></h1><p className="intro">A game of memory, poker instinct and nerve. Gather your people around a private table.</p>
      <div className="entry-grid"><section className="panel profile-panel"><div className="panel-label">YOUR PLAYER</div><label>Display name<input value={name} maxLength={18} onChange={e=>setName(e.target.value)}/></label><div className="panel-label avatar-label">CHOOSE AN AVATAR</div><div className="avatars">{avatars.map(a=><button key={a} className={avatar===a?'avatar active':'avatar'} onClick={()=>setAvatar(a)}>{a}</button>)}</div></section>
      <section className="panel room-panel"><div className="panel-label">START PLAYING</div><button className="primary-button" disabled={busy} onClick={createRoom}><Plus size={17}/> Create a private room</button><div className="or"><span/> OR <span/></div><label>Room code<input placeholder="e.g. K7P2Q" value={roomCode} onChange={e=>setRoomCode(e.target.value.toUpperCase())}/></label><label>Room password <span className="optional">OPTIONAL</span><input type="password" placeholder="If the host set one" value={password} onChange={e=>setPassword(e.target.value)}/></label><button className="secondary-button" disabled={busy} onClick={joinRoom}><DoorOpen size={17}/> Join room</button></section></div>
      {error&&<div className="error-box">{error}</div>}<div className="footnote"><Shield size={14}/> Private rooms · 2–8 players · No entry fee, ever</div></section>
    : <section className="table-view"><div className="table-heading"><div><div className="eyebrow">PRIVATE TABLE · ROUND {room.current_round||0}</div><h2>Room <em>{room.code}</em></h2></div><div className="heading-actions"><button className="secondary-button small" onClick={()=>{navigator.clipboard?.writeText(room.code);setNotice('Room code copied.')}}><Copy size={15}/> Copy invite code</button><button className="text-button" onClick={leave}><LogOut size={14}/> Leave</button></div></div>
      <div className="notice">{notice}</div>{error&&<div className="error-box">{error}</div>}
      <div className="game-layout"><section className="felt">
        <div className="felt-top"><span className="eyebrow">{phase==='lobby'?'WAITING ROOM':phase==='memorize'?'MEMORIZE THE BOARD':phase==='select'?'MAKE YOUR SELECTION':phase==='reveal'?'THE REVEAL':'MATCH COMPLETE'}</span>
          {['memorize','select'].includes(phase)?<span className={'timer '+(timerUrgent?'urgent':'')}>{`00:${countdownLabel}`}</span>:phase==='reveal'?<span className={'timer '+(timerUrgent?'urgent':'')}>NEXT ROUND · 00:{countdownLabel}</span>:<span className="timer">—</span>}</div>
        {phase==='lobby'?<div className="waiting"><div className="waiting-icon"><Spade size={34}/></div><h3>{allReady?'Everyone is ready.':'The table is yours.'}</h3><p>{players.length} of 8 players · {players.length<2?'Invite at least one friend to begin.':'Ready up to begin automatically.'}</p>
          <button className={myPlayer?.is_ready?'secondary-button':'primary-button'} disabled={busy} onClick={ready}>{myPlayer?.is_ready?'Cancel ready':'I’m ready'} <Check size={16}/></button>
          {isHost&&<label className="round-setting">MATCH LENGTH <select value={rounds} onChange={async e=>{const v=e.target.value;setRounds(v);if(roomId){const {error:e2}=await supabase!.rpc('set_room_round_limit',{p_room_id:roomId,p_round_limit:v==='Unlimited'?100:Number(v)});if(e2)setError(errText(e2))}}}>{['5','10','15','30','Unlimited'].map(x=><option key={x}>{x}</option>)}</select></label>}
          {isHost&&players.length>=2&&allReady&&<p className="subtle">The first round will start automatically.</p>}</div>
        : round?<><div className="phase-banner" key={phase}><span>{phase==='memorize'?'Memorise all 16 cards':phase==='select'?'Choose two cards, then lock in':'Selections revealed'}</span>{phase==='select'&&<span>{selected.length}/2 selected</span>}</div>
          {phase!=='memorize'&&<div className="shared-row"><span className="eyebrow">SHARED CARDS</span><div className="cards">{round.shared_cards.map((c,i)=><div className="deal-in" style={{animationDelay:`${i*100}ms`}} key={c.id}><PlayingCard card={c}/></div>)}</div></div>}
          <div className={'board-grid '+(phase==='memorize'?'board-deal':'')}>{round.board.map((c,i)=>{const isSelected=selected.includes(i+1);const isRevealed=revealedPositions.has(i+1);const face=phase==='memorize'||(phase==='reveal'&&isRevealed);return <button key={c.id} style={{animationDelay:`${i*35}ms`}} className={`board-card ${face?'face-up':'face-down'} ${isSelected?'chosen':''} ${phase==='reveal'&&isRevealed?'reveal-card':''}`} onMouseEnter={()=>hoverPosition(i+1)} onTouchStart={()=>hoverPosition(i+1)} onClick={()=>choosePosition(i+1)}>{face?<PlayingCard card={c}/>:<span className="card-back">✦</span>}</button>})}</div>
          <div className="game-controls"><span>{phase==='memorize'?'Study every position.':phase==='select'?locked?'Your choices are locked.':`${selected.length}/2 cards selected`:`${playerSelections.length} players revealed`}</span>
            {phase==='select'?<button className="primary-button" disabled={selected.length!==2||locked||busy} onClick={lockIn}>{locked?'Locked in':'Lock in selections'} <Check size={15}/></button>:phase==='reveal'&&isHost?<button className="primary-button" onClick={nextRound} disabled={busy}>Deal next round →</button>:phase==='reveal'?<span className="subtle">Next round starts automatically in {seconds} seconds…</span>:null}</div>
          {phase==='reveal'&&<div className="selection-summary">{playerSelections.map(s=>{const p=players.find(x=>x.user_id===s.user_id);return <span key={s.user_id}>{p?.avatar} {p?.display_name}: {s.positions.map(n=>round.board[n-1]?.rank+round.board[n-1]?.suit).join(' · ')}</span>})}</div>}
        </>:<div className="waiting"><RefreshCw/><p>Loading round…</p></div>}
      </section><aside className="players-panel"><div className="panel-label"><Users size={14}/> PLAYERS · {players.length}/8</div>{players.map(p=><div className="player-row" key={p.user_id}><span className="player-avatar">{p.avatar}</span><span className="player-name">{p.display_name}{p.user_id===userId&&<small>YOU</small>}{p.is_ready&&phase==='lobby'&&<small className="ready-tag">READY</small>}</span><b>{p.points}</b>{p.user_id===room.host_id&&<Crown size={15} className="crown"/>}<span className={'presence '+(p.is_connected?'online':'offline')}/></div>)}<div className="players-note">{players.length<2?'Waiting for friends to join…':`${players.filter(p=>p.is_connected).length} players connected`}</div></aside></div>
      <p className="demo-warning">Live multiplayer lobby · Server-timed phases · Private selections · Anonymous player sessions</p>
    </section>}
    <footer><span>MEMORY POKER © 2026</span><span>PLAY SHARP. TRUST YOUR MEMORY.</span></footer>
  </main>
}
function PlayingCard({card}:{card:Card}) { return <span className={`playing-card ${card.red?'red':''}`}><span>{card.rank}</span><strong>{card.suit}</strong></span> }
