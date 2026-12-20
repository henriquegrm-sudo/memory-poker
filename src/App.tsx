import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { supabase } from './lib/supabase'
import { configureAudio, playSfx, setAmbientScene, unlockAudio } from './lib/audio'
import { Crown, Copy, Plus, DoorOpen, Shield, Users, Spade, Volume2, VolumeX, Check, LogOut, RefreshCw } from 'lucide-react'

type Suit = '♠' | '♥' | '♦' | '♣'
type Card = { rank: string; suit: Suit; red: boolean; id: string }
type Player = { user_id: string; display_name: string; avatar: string; points: number; is_ready: boolean; is_connected: boolean; last_round_vote: boolean }
type Room = { id: string; code: string; room_name: string; host_id: string; round_limit: number; current_round: number; final_round_number: number|null; phase: 'lobby'|'memorize'|'select'|'reveal'|'finished'; phase_ends_at: string|null; status: string }
type PublicRoom = { room_id: string; room_code: string; room_name: string; password_protected: boolean; player_count: number }
type HandResult = { user_id: string; category: string; score: number }
type Round = { id: string; round_number: number; board: Card[]; shared_cards: Card[]; winner_id?: string|null; result: { selections?: {user_id:string;positions:number[]}[]; hand_results?: HandResult[]; winner_id?: string|null; tied?: boolean }|null }
const avatars = ['🦊','🦉','🐺','🦁','🐈‍⬛','🦅','🐻','🐉','🐯','🦄','🐸','🐵','🐼','🐨','🦝','🦔','🐙','🦋','🐬','🦜','🦚','🐧','🐮','🐹']
const errText = (e: any) => e?.message || 'Something went wrong. Please try again.'

export default function App() {
  const [name,setName] = useState('Player')
  const [avatar,setAvatar] = useState('🦊')
  const [roomCode,setRoomCode] = useState('')
  const [password,setPassword] = useState('')
  const [createRoomName,setCreateRoomName] = useState('Private Table')
  const [createRoomPassword,setCreateRoomPassword] = useState('')
  const [rounds,setRounds] = useState('10')
  const [roomId,setRoomId] = useState<string|null>(null)
  const [savedRoomId,setSavedRoomId] = useState<string|null>(null)
  const [returnSeconds,setReturnSeconds] = useState<number|null>(null)
  const [userId,setUserId] = useState<string|null>(null)
  const [room,setRoom] = useState<Room|null>(null)
  const [players,setPlayers] = useState<Player[]>([])
  const [round,setRound] = useState<Round|null>(null)
  const [roundHistory,setRoundHistory] = useState<Round[]>([])
  const [selected,setSelected] = useState<number[]>([])
  const selectedRef = useRef<number[]>([])
  const [locked,setLocked] = useState(false)
  const latestHoveredRef = useRef<number|null>(null)
  const hoverWriteRef = useRef<Promise<void>>(Promise.resolve())
  const [lastHovered,setLastHovered] = useState<number|null>(null)
  const [seconds,setSeconds] = useState(0)
  const [sound,setSound] = useState(()=>window.localStorage.getItem('memory-poker-audio-enabled')!=='off')
  const [musicVolume,setMusicVolume] = useState(()=>{const saved=window.localStorage.getItem('memory-poker-music-volume');return saved===null||saved==='22'?20:Number(saved)})
  const [sfxVolume,setSfxVolume] = useState(()=>{const saved=window.localStorage.getItem('memory-poker-sfx-volume');return saved===null||saved==='60'||saved==='65'?20:Number(saved)})
  const [audioSettingsOpen,setAudioSettingsOpen] = useState(false)
  const lastCountdownSoundRef = useRef<string|null>(null)
  const lastRevealSoundRef = useRef<string|null>(null)
  const lastMatchSoundRef = useRef<string|null>(null)
  const previousReadyRef = useRef<boolean|null>(null)
  const previousAllReadyRef = useRef<boolean|null>(null)
  const previousVoteRef = useRef<boolean|null>(null)
  const wasMemberRef = useRef(false)
  const [effectsEnabled,setEffectsEnabled] = useState(()=>window.localStorage.getItem('memory-poker-effects')!=='off')
  const [revealBanner,setRevealBanner] = useState<'winner'|'tie'|null>(null)
  const [matchBanner,setMatchBanner] = useState<'champion'|'defeat'|'draw'|null>(null)
  const [busy,setBusy] = useState(false)
  const [notice,setNotice] = useState('Create a room or join your friends.')
  const [error,setError] = useState('')
  const [managementTarget,setManagementTarget] = useState<string|null>(null)
  const [roomPasswordDraft,setRoomPasswordDraft] = useState('')
  const [publicRooms,setPublicRooms] = useState<PublicRoom[]>([])
  const [roomsLoading,setRoomsLoading] = useState(true)
  const [selectedPublicRoomCode,setSelectedPublicRoomCode] = useState<string|null>(null)
  const isHost = !!room && room.host_id===userId
  const myPlayer = players.find(p=>p.user_id===userId)
  const mySelection = round?.result?.selections?.find(s=>s.user_id===userId)?.positions ?? []
  const phase=room?.phase??'lobby'

  useEffect(()=>{
    window.localStorage.setItem('memory-poker-effects',effectsEnabled?'on':'off')
  },[effectsEnabled])

  useEffect(()=>{
    window.localStorage.setItem('memory-poker-audio-enabled',sound?'on':'off')
    window.localStorage.setItem('memory-poker-music-volume',String(musicVolume))
    window.localStorage.setItem('memory-poker-sfx-volume',String(sfxVolume))
    configureAudio(sound?musicVolume/100:0,sound?sfxVolume/100:0)
  },[sound,musicVolume,sfxVolume])

  useEffect(()=>{
    const nextScene: 'off'|'lobby'|'game' = !room ? 'lobby' : room.phase==='lobby' ? 'lobby' : ['memorize','select','reveal'].includes(room.phase) ? 'game' : 'off'
    setAmbientScene(nextScene)
  },[room?.id,room?.phase])

  useEffect(()=>{
    if(phase!=='select'||seconds<1||seconds>3||!round?.id)return
    // Play one distinct pulse on each of the final three timer ticks.
    const key=`${round.id}:selection-danger:${seconds}`
    if(lastCountdownSoundRef.current===key)return
    lastCountdownSoundRef.current=key
    playSfx('danger')
  },[phase,seconds,round?.id])

  useEffect(()=>{
    if(phase!=='reveal'||!round?.id||!round.result)return
    const key=`${round.id}:round-result`
    if(lastRevealSoundRef.current===key)return
    lastRevealSoundRef.current=key
    const winnerId=round.result.winner_id||round.winner_id||null
    playSfx(round.result.tied?'tie':winnerId===userId?'winner':winnerId?'loser':'tie')
  },[phase,round?.id,round?.result?.tied,round?.result?.winner_id,round?.winner_id,userId])

  useEffect(()=>{
    if(phase!=='finished'||!matchBanner||!room?.id)return
    const key=`${room.id}:match-result`
    if(lastMatchSoundRef.current===key)return
    lastMatchSoundRef.current=key
    playSfx(matchBanner==='champion'?'winner':matchBanner==='draw'?'tie':'loser')
  },[phase,matchBanner,room?.id])

  useEffect(()=>{
    if(!myPlayer)return
    if(previousReadyRef.current===false&&myPlayer.is_ready)playSfx('ready')
    previousReadyRef.current=myPlayer.is_ready
    if(previousVoteRef.current===false&&myPlayer.last_round_vote)playSfx('last-round')
    previousVoteRef.current=myPlayer.last_round_vote
  },[myPlayer?.is_ready,myPlayer?.last_round_vote,userId])


  useEffect(()=>{
    if(myPlayer){wasMemberRef.current=true;return}
    if(wasMemberRef.current&&roomId){
      wasMemberRef.current=false
      playSfx('kicked')
    }
  },[myPlayer?.user_id,roomId])

  useEffect(()=>{
    if(room?.phase!=='finished'||!userId||players.length===0){setMatchBanner(null);return}
    const highScore=Math.max(...players.map(player=>player.points))
    const leaders=players.filter(player=>player.points===highScore)
    if(leaders.length>1){setMatchBanner('draw');return}
    setMatchBanner(leaders[0]?.user_id===userId?'champion':'defeat')
  },[room?.phase,room?.id,userId,players])

  useEffect(()=>{
    if(room?.phase!=='reveal'||!round?.result)return
    const winnerId=round.result.winner_id||round.winner_id||null
    const isTie=!!round.result.tied
    const isWinner=!!winnerId&&winnerId===userId
    if(!isTie&&!isWinner){setRevealBanner(null);return}
    setRevealBanner(isTie?'tie':'winner')
    const timer=window.setTimeout(()=>setRevealBanner(null),2000)
    return ()=>window.clearTimeout(timer)
  },[room?.phase,round?.id,round?.result?.tied,round?.result?.winner_id,round?.winner_id,userId])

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

  const loadPublicRooms = useCallback(async () => {
    if(!supabase)return
    const {data,error:loadError}=await supabase.rpc('list_waiting_rooms')
    if(loadError)throw loadError
    setPublicRooms((data||[]) as PublicRoom[])
  },[])

  useEffect(()=>{
    if(roomId||!supabase)return
    let alive=true
    let inFlight=false
    const update=async()=>{
      if(inFlight)return
      inFlight=true
      try{
        await ensureAuth()
        const {data,error:loadError}=await supabase!.rpc('list_waiting_rooms')
        if(loadError)throw loadError
        if(alive)setPublicRooms((data||[]) as PublicRoom[])
      }catch(e){
        if(alive)setError(errText(e))
      }finally{
        if(alive)setRoomsLoading(false)
        inFlight=false
      }
    }
    void update()
    const timer=window.setInterval(()=>{void update()},5000)
    return()=>{alive=false;window.clearInterval(timer)}
  },[roomId,ensureAuth])

  const refresh = useCallback(async (id:string) => {
    if(!supabase) return
    // Finish queued hover/selection writes before reading the server copy; otherwise
    // the polling refresh can briefly replace a newer local hover with stale data.
    await hoverWriteRef.current
    const [r,p]=await Promise.all([
      supabase.from('rooms').select('*').eq('id',id).maybeSingle(),
      supabase.from('room_players').select('*').eq('room_id',id).order('joined_at')
    ])
    if(r.error) throw r.error
    if(p.error) throw p.error
    if(!r.data){if(userId){window.localStorage.removeItem(`memory-poker-active-room:${userId}`);setSavedRoomId(null)}setRoomId(null);setRoom(null);setPlayers([]);setRound(null);setRoundHistory([]);return}
    setRoom(r.data as Room);setPlayers((p.data||[]) as Player[])
    const {data:history,error:re}=await supabase.from('rounds').select('*').eq('room_id',id).order('round_number',{ascending:true})
    if(re) throw re
    const allRounds=(history||[]) as Round[]
    const rd=allRounds.length?allRounds[allRounds.length-1]:null
    setRoundHistory(allRounds)
    setRound(rd)
    if(rd && userId){
      const {data:own,error:oe}=await supabase.from('player_selections').select('selected_positions,last_hovered_position,submitted_at').eq('round_id',rd.id).eq('user_id',userId).maybeSingle()
      if(oe) throw oe
      if(own){const positions=own.selected_positions||[];selectedRef.current=positions;setSelected(positions);setLastHovered(own.last_hovered_position??null);latestHoveredRef.current=own.last_hovered_position??null;setLocked(!!own.submitted_at)}
      else {selectedRef.current=[];setSelected([]);setLastHovered(null);latestHoveredRef.current=null;setLocked(false)}
    } else if(!rd) {selectedRef.current=[];setSelected([]);setLastHovered(null);latestHoveredRef.current=null;setLocked(false)}
  },[userId])

  // The return grace period is calculated by Postgres, not the browser clock.
  // Polling this RPC also triggers server-side expiry cleanup if this player is
  // the only browser still open after leaving the room view.
  useEffect(()=>{
    if(!savedRoomId||roomId||!supabase||!userId){
      setReturnSeconds(null)
      return
    }
    let alive=true
    let inFlight=false
    const tick=async()=>{
      if(inFlight)return
      inFlight=true
      try{
        const {data,error:e}=await supabase!.rpc('get_room_return_status',{p_room_id:savedRoomId})
        if(e)throw e
        if(!alive)return
        if(!data?.member){
          window.localStorage.removeItem(`memory-poker-active-room:${userId}`)
          setSavedRoomId(null)
          setReturnSeconds(null)
        }else{
          setReturnSeconds(Math.max(0,Number(data.remaining_seconds??0)))
        }
      }catch(e){
        if(alive)setError(errText(e))
      }finally{inFlight=false}
    }
    void tick()
    const timer=window.setInterval(()=>{void tick()},1000)
    return()=>{alive=false;window.clearInterval(timer)}
  },[savedRoomId,roomId,userId])

  // Restore the player's authentication identity, but always start at Home.
  // Players can explicitly rejoin a room using its invite code.
  useEffect(()=>{
    const client = supabase
    if(!client)return
    let cancelled=false
    const restoreSession=async()=>{
      try{
        const {data,error:sessionError}=await client.auth.getSession()
        if(sessionError)throw sessionError
        const uid=data.session?.user?.id
        if(!uid||cancelled)return
        setUserId(uid)
        const rememberedRoomId=window.localStorage.getItem(`memory-poker-active-room:${uid}`)
        if(rememberedRoomId) setSavedRoomId(rememberedRoomId)
      }catch(e){
        if(!cancelled)setError(errText(e))
      }
    }
    void restoreSession()
    const {data:{subscription}}=client.auth.onAuthStateChange((_event,session)=>{
      if(cancelled)return
      if(session?.user){
        setUserId(session.user.id)
        const rememberedRoomId=window.localStorage.getItem(`memory-poker-active-room:${session.user.id}`)
        setSavedRoomId(rememberedRoomId)
      }else{
        setUserId(null)
        setSavedRoomId(null)
      }
    })
    return()=>{cancelled=true;subscription.unsubscribe()}
  },[])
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
            // Flush the latest hover candidate before asking the server to resolve a timeout.
            await hoverWriteRef.current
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
    beat();const id=window.setInterval(beat,1000)
    return()=>window.clearInterval(id)
  },[roomId,userId])

  useEffect(()=>{selectedRef.current=[];setSelected([]);setLocked(false);latestHoveredRef.current=null;setLastHovered(null)},[room?.phase,round?.id])
  useEffect(()=>{if(room)setRounds(room.round_limit===100?'Unlimited':String(room.round_limit))},[room?.round_limit])

  async function createRoom(){
    if(!createRoomName.trim()){setError('Enter a name for your room.');return}
    setBusy(true);setError('')
    try{const uid=await ensureAuth();const {data,error:e}=await supabase!.rpc('create_room',{p_display_name:name.trim()||'Player',p_avatar:'🦊',p_round_limit:rounds==='Unlimited'?100:Number(rounds),p_password:createRoomPassword||null,p_room_name:createRoomName.trim()});if(e)throw e
      setUserId(uid);window.localStorage.setItem(`memory-poker-active-room:${uid}`,data);setSavedRoomId(data);setRoomId(data);setNotice('Your table is ready. Share the room code with your friends.');await refresh(data)
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }
  async function joinRoomByCode(code:string,roomPassword:string){
    if(!code.trim()){setError('Enter a room code first.');return}
    setBusy(true);setError('')
    try{const uid=await ensureAuth();const {data,error:e}=await supabase!.rpc('join_room',{p_code:code.trim(),p_display_name:name.trim()||'Player',p_avatar:avatar,p_password:roomPassword||null});if(e)throw e
      setUserId(uid);window.localStorage.setItem(`memory-poker-active-room:${uid}`,data);setSavedRoomId(data);setRoomId(data);setSelectedPublicRoomCode(null);setNotice('You joined the table. Get ready when everyone is here.');await refresh(data)
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }
  async function joinRoom(){
    await joinRoomByCode(roomCode,password)
  }
  function choosePublicRoom(listedRoom:PublicRoom){
    setRoomCode(listedRoom.room_code)
    setPassword('')
    setError('')
    if(listedRoom.password_protected){
      setSelectedPublicRoomCode(listedRoom.room_code)
      return
    }
    setSelectedPublicRoomCode(null)
    void joinRoomByCode(listedRoom.room_code,'')
  }
  async function returnToGameRoom(){
    if(!savedRoomId)return
    setBusy(true);setError('')
    try{
      const uid=await ensureAuth()
      const {data:rememberedRoom,error:roomError}=await supabase!.from('rooms').select('code').eq('id',savedRoomId).maybeSingle()
      if(roomError)throw roomError
      if(!rememberedRoom?.code)throw new Error('That room is no longer available. You can create or join another room.')
      const {data,error:joinError}=await supabase!.rpc('join_room',{
        p_code:rememberedRoom.code,
        p_display_name:name.trim()||'Player',
        p_avatar:avatar,
        p_password:null
      })
      if(joinError)throw joinError
      setUserId(uid)
      setRoomId(data)
      setSavedRoomId(data)
      window.localStorage.setItem(`memory-poker-active-room:${uid}`,data)
      setNotice('Welcome back. You have returned to your previous table.')
      await refresh(data)
    }catch(e){
      const message=errText(e)
      setError(message)
      if(message.includes('Room not found')||message.includes('no longer available')||message.includes('not in this room')){
        if(userId)window.localStorage.removeItem(`memory-poker-active-room:${userId}`)
        setSavedRoomId(null)
      }
    }finally{setBusy(false)}
  }
  async function ready(){if(!roomId)return;setBusy(true);setError('');try{const {error:e}=await supabase!.rpc('set_player_ready',{p_room_id:roomId,p_ready:!myPlayer?.is_ready});if(e)throw e;await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function startRound(){if(!roomId)return;setBusy(true);setError('');try{const {error:e}=await supabase!.rpc('start_memory_round',{p_room_id:roomId});if(e)throw e;await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function lockIn(){if(!roomId||selected.length!==2)return;setBusy(true);setError('');try{await hoverWriteRef.current;const {error:e}=await supabase!.rpc('submit_selection',{p_room_id:roomId,p_positions:selected,p_last_hovered:latestHoveredRef.current??lastHovered,p_lock:true});if(e)throw e;setLocked(true);setNotice('Selections locked. Waiting for the other players…');await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function persistDraft(positions:number[],hover:number|null){
    if(!roomId||!supabase)return
    // Serialize writes so a slower earlier hover cannot overwrite a newer one.
    const write=hoverWriteRef.current.then(async()=>{
      const {error:e}=await supabase!.rpc('submit_selection',{p_room_id:roomId,p_positions:positions,p_last_hovered:hover,p_lock:false})
      if(e) throw e
    })
    hoverWriteRef.current=write.catch(e=>{setError(errText(e))})
    await hoverWriteRef.current
  }
  function choosePosition(pos:number){
    if(phase!=='select'||locked)return
    latestHoveredRef.current=pos
    setLastHovered(pos)
    const current=selectedRef.current
    const next=current.includes(pos)?current.filter(x=>x!==pos):current.length<2?[...current,pos]:[current[1],pos]
    selectedRef.current=next
    setSelected(next)
    void persistDraft(next,pos)
  }
  function hoverPosition(pos:number){
    // Update immediately on every card entry. This local ref is the authoritative
    // fallback candidate for this browser; persist every new hover so timeout
    // resolution on the server sees the same latest card.
    if(latestHoveredRef.current===pos)return
    latestHoveredRef.current=pos
    setLastHovered(pos)
    if(phase==='select' && !locked) void persistDraft(selectedRef.current,pos)
  }
  function leave(){if(!roomId)return;setRoomId(null);setRoom(null);setPlayers([]);setRound(null);setRoundHistory([]);setNotice('You are back at Home. Your place in the room is saved.')}
  async function leaveGamePermanently(){
    if(!savedRoomId)return
    setBusy(true);setError('')
    try{
      const {error:e}=await supabase!.rpc('leave_game_room',{p_room_id:savedRoomId})
      if(e)throw e
      if(userId)window.localStorage.removeItem(`memory-poker-active-room:${userId}`)
      setSavedRoomId(null);setRoomId(null);setRoom(null);setPlayers([]);setRound(null);setRoundHistory([])
      setNotice('You have left the game and been removed from the room.')
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }
  async function changeAvatar(nextAvatar:string){
    if(!roomId||!myPlayer||nextAvatar===myPlayer.avatar)return
    setBusy(true);setError('')
    try{
      const {error:e}=await supabase!.rpc('set_player_avatar',{p_room_id:roomId,p_avatar:nextAvatar})
      if(e)throw e
      setAvatar(nextAvatar)
      await refresh(roomId)
      setNotice('Your avatar has been updated.')
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }
  async function playAgain(){if(!roomId)return;setBusy(true);setError('');try{const {error:e}=await supabase!.rpc('reset_memory_match',{p_room_id:roomId});if(e)throw e;setNotice('A new match is ready. Everyone can ready up again.');await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}
  async function toggleLastRoundVote(){if(!roomId)return;setBusy(true);setError('');try{const {data,error:e}=await supabase!.rpc('toggle_last_round_vote',{p_room_id:roomId});if(e)throw e;if(data?.passed)setNotice('The players have voted. The next round will be the final round.');else setNotice(data?.voted?'Your last-round vote has been recorded.':'Your last-round vote has been removed.');await refresh(roomId)}catch(e){setError(errText(e))}finally{setBusy(false)}}


  async function updateRoomPassword(){
    if(!roomId||!isHost||phase!=='lobby')return
    setBusy(true);setError('')
    try{
      const {error:e}=await supabase!.rpc('host_set_room_password',{p_room_id:roomId,p_password:roomPasswordDraft})
      if(e)throw e
      setRoomPasswordDraft('')
      setNotice(roomPasswordDraft.trim()?'Room password saved. Share it with players you want to invite.':'Room password removed. The room is now open to anyone with the code.')
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }

  async function kickRoomPlayer(targetUserId:string){
    if(!roomId||!isHost||phase!=='lobby'||targetUserId===userId)return
    setBusy(true);setError('');setManagementTarget(null)
    try{
      const {error:e}=await supabase!.rpc('host_kick_player',{p_room_id:roomId,p_target_user_id:targetUserId})
      if(e)throw e
      setNotice('The player has been removed from the waiting room.')
      await refresh(roomId)
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }
  async function transferRoomHost(targetUserId:string){
    if(!roomId||!isHost||phase!=='lobby'||targetUserId===userId)return
    setBusy(true);setError('');setManagementTarget(null)
    try{
      const {error:e}=await supabase!.rpc('host_transfer_room',{p_room_id:roomId,p_target_user_id:targetUserId})
      if(e)throw e
      setNotice('Host role transferred. Your friend is now the host.')
      await refresh(roomId)
    }catch(e){setError(errText(e))}finally{setBusy(false)}
  }

  const activePlayers=players.filter(p=>p.is_connected)
  const voteCount=activePlayers.filter(p=>p.last_round_vote).length
  const voteThreshold=Math.floor(activePlayers.length/2)+1
  const previousVotePassedRef=useRef<boolean|null>(null)
  useEffect(()=>{
    const passed=activePlayers.length>0&&voteCount>=voteThreshold
    if(previousVotePassedRef.current===false&&passed)playSfx('vote-passed')
    previousVotePassedRef.current=passed
  },[voteCount,voteThreshold,activePlayers.length,room?.id])
  const allReady=activePlayers.length>=2&&activePlayers.every(p=>p.is_ready)

  useEffect(()=>{
    if(previousAllReadyRef.current===false&&isHost&&allReady)playSfx('all-ready')
    previousAllReadyRef.current=allReady
  },[allReady,isHost,room?.id])
  const revealedPositions=useMemo(()=>new Set((round?.result?.selections||[]).flatMap(s=>s.positions)),[round?.result])
  const playerSelections=round?.result?.selections||[]
  const roundWinnerId=round?.result?.winner_id||round?.winner_id||null
  const winningSelection=roundWinnerId?playerSelections.find(selection=>selection.user_id===roundWinnerId):undefined
  const winningPositions=useMemo(()=>new Set(winningSelection?.positions||[]),[winningSelection])
  const roundWinner=players.find(player=>player.user_id===roundWinnerId)
  const countdownLabel=seconds.toString().padStart(2,'0')
  const timerUrgent=seconds<=5
  const topScore=players.length?Math.max(...players.map(p=>p.points)):0
  const matchLeaders=players.filter(p=>p.points===topScore)

  return <main onPointerDown={unlockAudio} className={"app-shell "+(effectsEnabled&&phase==="select"&&seconds>0&&seconds<=3?"selection-danger-active":"")}>
    <header className="topbar"><a className="brand" href="#"><span className="brand-mark"><Spade size={21}/></span><span>MEMORY <b>POKER</b></span></a><div className="top-actions"><span className="online-dot"/> LIVE TABLES <button className="icon-button" onClick={()=>{const next=!sound;configureAudio(next?musicVolume/100:0,next?sfxVolume/100:0);setSound(next)}} aria-label={sound?"Mute all audio":"Enable audio"} title={sound?"Mute all audio":"Enable audio"}>{sound?<Volume2 size={18}/>:<VolumeX size={18}/>}</button><div className="audio-settings-wrap"><button className="icon-button audio-settings-button" onClick={()=>setAudioSettingsOpen(!audioSettingsOpen)} aria-label="Audio settings" title="Audio settings">♫</button>{audioSettingsOpen&&<div className="audio-settings-panel"><div className="audio-settings-title">AUDIO SETTINGS</div><label>Music volume <strong>{musicVolume}%</strong><input type="range" min="0" max="100" value={musicVolume} onChange={e=>setMusicVolume(Number(e.target.value))}/></label><label>Sound effects <strong>{sfxVolume}%</strong><input type="range" min="0" max="100" value={sfxVolume} onChange={e=>setSfxVolume(Number(e.target.value))}/></label><p>Music and effects are original sounds created for Memory Poker.</p></div>}</div><button className={"icon-button effects-toggle "+(!effectsEnabled?"effects-off":"")} onClick={()=>setEffectsEnabled(!effectsEnabled)} aria-label={effectsEnabled?"Turn visual effects off":"Turn visual effects on"} title={effectsEnabled?"Visual effects on — click to disable":"Visual effects off — click to enable"}><span className="effects-glyph">✧</span></button></div></header>
    {effectsEnabled&&phase==="select"&&seconds>0&&seconds<=3&&<div className="selection-danger-overlay" aria-hidden="true"/>}
    {effectsEnabled&&revealBanner&&<div className={"reveal-announcement "+(revealBanner==="tie"?"tie-announcement":"winner-announcement")} role="status"><span>{revealBanner==="tie"?"TIE":"WINNER"}</span></div>}
    {effectsEnabled&&phase==="finished"&&matchBanner&&<div className={"match-finale "+matchBanner+"-finale"} role="status" aria-live="polite"><div className="finale-backdrop"/>{matchBanner==="champion"&&<div className="finale-confetti" aria-hidden="true">{Array.from({length:36},(_,i)=><i key={i} style={{"--i":i,"--x":`${(i*47)%100}%`,"--delay":`${(i%9)*-0.17}s`,"--h":`${(i*41)%360}deg`} as React.CSSProperties}/>)}</div>}<div className="finale-content"><span className="finale-symbol">{matchBanner==="champion"?"♛":matchBanner==="draw"?"✦":"♠"}</span><strong>{matchBanner==="champion"?"CHAMPION":matchBanner==="draw"?"MATCH DRAW":"DEFEAT"}</strong><span>{matchBanner==="champion"?"THE TABLE IS YOURS":matchBanner==="draw"?"AN EVENLY MATCHED TABLE": "THE NEXT HAND IS YOURS TO WIN"}</span></div></div>}
    {!room ? <section className="home"><div className="eyebrow">THE PRIVATE MEMORY CLUB</div><h1>Remember what<br/><em>they forgot.</em></h1><p className="intro">A game of memory, poker instinct and nerve. Gather your people around a private table.</p>
      {savedRoomId&&<div className="return-room-panel"><div><strong>YOU HAVE A GAME IN PROGRESS</strong><span>Your previous table is saved. Return without losing your place.</span><span className="return-expiry">Automatic removal in {returnSeconds===null?'checking…':`${String(Math.floor(returnSeconds/60)).padStart(2,'0')}:${String(returnSeconds%60).padStart(2,'0')}`}</span></div><div className="return-room-actions"><button className="primary-button" disabled={busy} onClick={returnToGameRoom}><DoorOpen size={17}/> Return to Game Room</button><button className="secondary-button leave-game-button" disabled={busy} onClick={leaveGamePermanently}><LogOut size={15}/> Leave Game</button></div></div>}<div className="entry-grid"><section className="panel profile-panel"><div className="panel-label">YOUR PLAYER</div><label>Display name<input value={name} maxLength={18} onChange={e=>setName(e.target.value)}/></label><p className="avatar-hint">Choose your avatar after entering the waiting room.</p></section>
      <section className="panel room-panel"><div className="panel-label">CREATE A PRIVATE ROOM</div><label>Room name<input value={createRoomName} maxLength={30} onChange={e=>setCreateRoomName(e.target.value)} placeholder="e.g. Friday Night Poker"/></label><label>Room password <span className="optional">OPTIONAL</span><input type="password" value={createRoomPassword} maxLength={64} onChange={e=>setCreateRoomPassword(e.target.value)} placeholder="Set a password for your friends"/></label><button className="primary-button" disabled={busy} onClick={createRoom}><Plus size={17}/> Create a private room</button><div className="or"><span/> OR <span/></div><div className="panel-label">JOIN AN EXISTING ROOM</div><label>Room code<input placeholder="e.g. K7P2Q" value={roomCode} onChange={e=>setRoomCode(e.target.value.toUpperCase())}/></label><label>Room password <span className="optional">IF REQUIRED</span><input type="password" placeholder="If the host set one" value={password} onChange={e=>setPassword(e.target.value)}/></label><button className="secondary-button" disabled={busy} onClick={joinRoom}><DoorOpen size={17}/> Join room</button></section></div>
      <section className="public-rooms-panel">
        <div className="public-rooms-heading"><div><div className="panel-label">OPEN TABLES</div><h2>Waiting rooms</h2><p>Join a table that is gathering players. Games already in progress are not listed.</p></div><button className="rooms-refresh-button" onClick={()=>{setRoomsLoading(true);void loadPublicRooms().catch(e=>setError(errText(e))).finally(()=>setRoomsLoading(false))}} aria-label="Refresh waiting rooms" title="Refresh waiting rooms"><RefreshCw size={15}/></button></div>
        {roomsLoading?<div className="rooms-empty">Looking for available tables…</div>:publicRooms.length===0?<div className="rooms-empty">No waiting rooms at the moment. Create one and invite your friends.</div>:<div className="public-room-list">{publicRooms.map(listedRoom=><div className="public-room-row" key={listedRoom.room_id}>
          <div className="public-room-main"><strong>{listedRoom.room_name||'Private Table'}</strong><span className="public-room-code">CODE · {listedRoom.room_code}</span></div>
          <div className="public-room-meta"><span className={listedRoom.password_protected?'room-protected':'room-open'}>{listedRoom.password_protected?'PASSWORD':'OPEN'}</span><span><Users size={14}/>{listedRoom.player_count}/8</span></div>
          {selectedPublicRoomCode===listedRoom.room_code?<div className="public-room-password"><input type="password" value={password} onChange={e=>setPassword(e.target.value)} placeholder="Enter room password" aria-label="Room password" onKeyDown={e=>{if(e.key==='Enter')void joinRoomByCode(listedRoom.room_code,password)}}/><button className="primary-button" disabled={busy||!password} onClick={()=>void joinRoomByCode(listedRoom.room_code,password)}>Join</button><button className="text-button" onClick={()=>setSelectedPublicRoomCode(null)}>Cancel</button></div>:<button className="secondary-button small" disabled={busy||listedRoom.player_count>=8} onClick={()=>choosePublicRoom(listedRoom)}>{listedRoom.password_protected?'Enter password':'Join table'} <DoorOpen size={14}/></button>}
        </div>)}</div>}
      </section>
      {error&&<div className="error-box">{error}</div>}<div className="footnote"><Shield size={14}/> Private rooms · 2–8 players · No entry fee, ever</div></section>
    : <section className="table-view"><div className="table-heading"><div><div className="eyebrow">PRIVATE TABLE · ROUND {room.current_round||0}</div><h2>{room.room_name||'Private Table'} <em className="room-code">{room.code.split("").map((char,i)=><span key={i} className={/\d/.test(char)?"room-code-digit":""}>{char}</span>)}</em></h2>
          <div className="match-length-label">MATCH LENGTH · {room.round_limit===100?'UNLIMITED':`${room.round_limit} ROUNDS`}</div>{isHost&&phase==='lobby'&&<div className="room-password-editor"><label htmlFor="waiting-room-password">ROOM PASSWORD</label><input id="waiting-room-password" type="password" autoComplete="new-password" maxLength={64} placeholder="Set, change or clear" value={roomPasswordDraft} onChange={e=>setRoomPasswordDraft(e.target.value)}/><button className="secondary-button small" disabled={busy} onClick={updateRoomPassword}>Save</button><span>Leave blank and save to remove</span></div>}</div><div className="heading-actions"><button className="secondary-button small" onClick={()=>{navigator.clipboard?.writeText(room.code);setNotice('Room code copied.')}}><Copy size={15}/> Copy invite code</button><button className="text-button" onClick={leave}><DoorOpen size={14}/> Home</button></div></div>
      <div className="notice">{room.final_round_number?(phase==="finished"?`THE PLAYERS VOTED FOR THE LAST ROUND · ROUND ${room.final_round_number} WAS THE FINAL ROUND.`:`THE PLAYERS HAVE VOTED · ROUND ${room.final_round_number} WILL BE THE FINAL ROUND.`):notice}</div>{error&&<div className="error-box">{error}</div>}
      <div className="game-layout"><section className="felt">
        <div className="felt-top"><span className="eyebrow">{phase==='lobby'?'WAITING ROOM':phase==='memorize'?'MEMORIZE THE BOARD':phase==='select'?'MAKE YOUR SELECTION':phase==='reveal'?'THE REVEAL':'MATCH COMPLETE'}</span>
          {['memorize','select'].includes(phase)?<span className={'timer '+(timerUrgent?'urgent':'')}>{`00:${countdownLabel}`}</span>:phase==='reveal'?<span className={'timer '+(timerUrgent?'urgent':'')}>NEXT ROUND · 00:{countdownLabel}</span>:<span className="timer">—</span>}</div>
        {phase!=='lobby'&&phase!=='finished'&&<div className="round-counter">{room.round_limit===100&&!room.final_round_number?<>ROUND {room.current_round} / <strong>∞</strong></>:<>ROUND {room.current_round} / {room.final_round_number??room.round_limit}{room.final_round_number&&room.current_round===room.final_round_number?<strong className="round-final-label"> · FINAL ROUND</strong>:<span> · {Math.max(0,(room.final_round_number??room.round_limit)-room.current_round)} LEFT</span>}</>}</div>}
        {phase==='lobby'?<div className="waiting"><div className="waiting-icon"><Spade size={34}/></div><div className="room-avatar-picker"><div className="panel-label">CHOOSE YOUR AVATAR</div><div className="avatars">{avatars.map(a=>{const taken=players.some(p=>p.user_id!==userId&&p.is_connected&&p.avatar===a);return <button key={a} title={taken?'Already chosen by another player':a} disabled={busy||taken} className={(myPlayer?.avatar===a?'avatar active':'avatar')+(taken?' avatar-taken':'')} onClick={()=>changeAvatar(a)}>{a}</button>})}</div><p className="avatar-hint">Each player has a unique avatar. You can change yours while waiting.</p></div><h3>{allReady?'Everyone is ready.':'The table is yours.'}</h3><p>{activePlayers.length} of 8 players online · {activePlayers.length<2?'Invite at least one friend to begin.':'Everyone must be ready before the host can start.'}</p>
          <button className={myPlayer?.is_ready?'secondary-button':'primary-button'} disabled={busy} onClick={ready}>{myPlayer?.is_ready?'Cancel ready':'I’m ready'} <Check size={16}/></button>
          {isHost&&<label className="round-setting">MATCH LENGTH <select value={rounds} onChange={async e=>{const v=e.target.value;setRounds(v);if(roomId){const {error:e2}=await supabase!.rpc('set_room_round_limit',{p_room_id:roomId,p_round_limit:v==='Unlimited'?100:Number(v)});if(e2)setError(errText(e2))}}}>{['5','10','15','30','Unlimited'].map(x=><option key={x}>{x}</option>)}</select></label>}
          {isHost&&activePlayers.length>=2&&allReady&&<button className="primary-button start-button" disabled={busy} onClick={startRound}>Start Game <Spade size={15}/></button>}{isHost&&activePlayers.length>=2&&!allReady&&<p className="subtle">Waiting for every connected player to be ready.</p>}</div>
        : phase==='finished'?<div className="endgame"><div className="endgame-kicker">THE FINAL HAND</div><h3>{roundHistory.length===0?'Room ended':matchLeaders.length===1?`${matchLeaders[0].display_name} wins`:matchLeaders.length>1?'The match is tied':'Match complete'}</h3><p className="endgame-subtitle">{activePlayers.length<=1?'Only one player remains. The room has ended.':`Final standings after ${roundHistory.length} rounds.`}</p><div className="final-scoreboard">{[...players].sort((a,b)=>b.points-a.points).map((p,i)=><div className={'final-player '+(p.points===topScore?'top-player':'')} key={p.user_id}><span className="final-avatar">{p.avatar}</span><span className="final-name">{p.display_name}{p.points===topScore&&<small>{matchLeaders.length>1?'JOINT TOP SCORE':'MATCH WINNER'}</small>}</span><strong>{p.points}</strong><span className="point-label">PTS</span></div>)}</div><div className="history-heading">ROUND-BY-ROUND RESULTS</div><div className="round-history">{roundHistory.map(r=>{const results=r.result?.hand_results||[];const winner=r.result?.winner_id||r.winner_id;const winnerPlayer=players.find(p=>p.user_id===winner);const selections=r.result?.selections||[];return <div className="history-row history-detail-row" key={r.id}><div className="history-row-heading"><span className="history-round">ROUND {r.round_number}</span><span className={'history-winner '+(winner?'history-winner-glow':'')}>{winnerPlayer?`🏆 ${winnerPlayer.avatar} ${winnerPlayer.display_name}`:r.result?.tied?'TIE · NO ROUND POINT':'NO WINNER'}</span><span className="history-hand">{winner?results.find(h=>h.user_id===winner)?.category||'Winner':''}</span></div><div className="history-card-line"><span className="history-mini-label">SHARED</span><div className="history-mini-cards">{(r.shared_cards||[]).map((card,i)=><PlayingCard key={card.id||i} card={card}/>)}</div></div><div className="history-selections">{selections.map(selection=>{const player=players.find(p=>p.user_id===selection.user_id);const hand=results.find(result=>result.user_id===selection.user_id);return <div className={'history-selection '+(selection.user_id===winner?'history-selection-winner':'')} key={selection.user_id}><div className="history-selection-player"><span>{player?.avatar||'👤'}</span><strong>{player?.display_name||'Player'}</strong>{hand&&<small>{hand.category} · {hand.score} PTS</small>}{selection.user_id===winner&&<b className="history-crown">ROUND WINNER</b>}</div><div className="history-mini-cards">{selection.positions.map((position,i)=>{const card=r.board?.[position-1];return card?<PlayingCard key={card.id||i} card={card}/>:null})}</div></div>})}</div></div>})}</div><div className="endgame-actions"><button className="secondary-button" onClick={leave} disabled={busy}><LogOut size={15}/> Back to home</button>{isHost?<button className="primary-button" onClick={playAgain} disabled={busy}><RefreshCw size={15}/> Play again</button>:<span className="subtle">The host can start another match.</span>}</div></div>
        : round?<><div className="phase-banner" key={phase}><span>{phase==='memorize'?'Memorise all 16 cards':phase==='select'?'Choose two cards, then lock in':'Selections revealed'}</span>{phase==='select'&&<span>{selected.length}/2 selected</span>}</div>
          {phase!=='memorize'&&!(phase==='reveal'&&roundWinner&&winningSelection)&&<div className="shared-row"><span className="eyebrow">SHARED CARDS</span><div className="cards">{round.shared_cards.map((c,i)=><div className="deal-in" style={{animationDelay:`${i*100}ms`}} key={c.id}><PlayingCard card={c}/></div>)}</div></div>}
          {phase==='reveal'&&roundWinner&&winningSelection&&<div className="winning-combination"><div className="winning-combination-heading"><span className="winner-crown">♛</span><strong>{roundWinner.avatar} {roundWinner.display_name.toUpperCase()} · ROUND WINNER</strong><span>{round.result?.hand_results?.find(h=>h.user_id===roundWinnerId)?.category||'WINNING HAND'}</span></div><div className="winning-combination-cards">{round.shared_cards.map((card,i)=><div className="combo-card shared-combo-card" key={`shared-${card.id}`} style={{animationDelay:`${i*70}ms`}}><PlayingCard card={card}/></div>)}{winningSelection.positions.map((position,i)=>{const card=round.board[position-1];return card?<div className="combo-card winning-pick-card" key={`pick-${card.id}`} style={{animationDelay:`${350+i*160}ms`}}><PlayingCard card={card}/></div>:null})}</div><div className="winning-combination-caption">THE FIVE-CARD WINNING COMBINATION</div></div>}
          {phase==='reveal'&&!roundWinner&&<div className="winning-combination no-round-winner"><strong>{round.result?.tied?'ROUND TIED':'NO ROUND WINNER'}</strong><span>{round.result?.tied?'No single player won this hand.':'No winning hand was recorded.'}</span></div>}
          <div className={'board-grid '+(phase==='memorize'?'board-deal':'')}>{round.board.map((c,i)=>{const isSelected=selected.includes(i+1);const isRevealed=phase==='reveal'&&revealedPositions.has(i+1);const face=phase==='memorize'||(phase==='reveal'&&isRevealed);const isWinningCard=phase==='reveal'&&winningPositions.has(i+1);return <button key={c.id} style={{animationDelay:`${i*35}ms`}} className={`board-card ${face?'face-up':'face-down'} ${isSelected?'chosen':''} ${isRevealed?'reveal-card':''} ${isWinningCard?'winning-board-card':''}`} onMouseEnter={()=>hoverPosition(i+1)} onPointerEnter={()=>hoverPosition(i+1)} onTouchStart={()=>hoverPosition(i+1)} onClick={()=>choosePosition(i+1)}>{face?<PlayingCard card={c}/>:<span className="card-back">✦</span>}{phase==='reveal'&&<span className="selection-avatars">{playerSelections.filter(s=>s.positions.includes(i+1)).map(s=>{const p=players.find(x=>x.user_id===s.user_id);return p?<span className="selection-avatar" key={s.user_id} title={p.display_name}>{p.avatar}</span>:null})}</span>}</button>})}</div>
          <div className="game-controls"><span>{phase==='memorize'?'Study every position.':phase==='select'?locked?'Your choices are locked.':`${selected.length}/2 cards selected`:`${playerSelections.length} players revealed`}</span>
            {phase==='select'?<button className="primary-button" disabled={selected.length!==2||locked||busy} onClick={lockIn}>{locked?'Locked in':'Lock in selections'} <Check size={15}/></button>:phase==='reveal'?<span className="subtle">Next round starts automatically in {seconds} seconds…</span>:null} {room.round_limit===100&&['memorize','select','reveal'].includes(phase)&&!room.final_round_number&&<button className={'secondary-button small last-round-button '+(myPlayer?.last_round_vote?'vote-active':'')} disabled={busy} onClick={toggleLastRoundVote}>{myPlayer?.last_round_vote?'Remove Last-Round Vote':'Vote for Last Round'} <span className="vote-count">{voteCount}/{voteThreshold}</span></button>}</div>
          {phase==='reveal'&&<div className="selection-summary">{playerSelections.map(s=>{const p=players.find(x=>x.user_id===s.user_id);return <span key={s.user_id}>{p?.avatar} {p?.display_name}: {s.positions.map(n=>round.board[n-1]?.rank+round.board[n-1]?.suit).join(' · ')}</span>})}</div>}
        </>:<div className="waiting"><RefreshCw/><p>Loading round…</p></div>}
      </section><aside className="players-panel"><div className="panel-label"><Users size={14}/> PLAYERS · {players.length}/8</div>{players.map(p=><div className={'player-row '+(phase==='reveal'&&p.user_id===roundWinnerId?'round-winner-player':'')} key={p.user_id}><span className="player-avatar">{p.avatar}</span>{isHost&&phase==='lobby'&&p.user_id!==userId?<button className={'player-name player-name-action '+(managementTarget===p.user_id?'management-open':'')} disabled={busy} onClick={()=>setManagementTarget(managementTarget===p.user_id?null:p.user_id)} aria-expanded={managementTarget===p.user_id}>{p.display_name}<small>PLAYER OPTIONS</small></button>:<span className="player-name">{p.display_name}{p.user_id===userId&&<small>YOU</small>}{p.is_ready&&phase==='lobby'&&<small className="ready-tag">READY</small>}{p.last_round_vote&&<small className="vote-tag" title="Voted for the last round">✦ VOTED</small>}{phase==='reveal'&&p.user_id===roundWinnerId&&<small className="round-winner-tag">ROUND WINNER</small>}</span>}<b>{p.points}</b>{p.user_id===room.host_id&&<Crown size={15} className="crown"/>}<span className={'presence '+(p.is_connected?'online':'offline')} title={p.is_connected?'Online':'Offline / reconnecting'} aria-label={p.is_connected?'Online':'Offline / reconnecting'}/>{isHost&&phase==='lobby'&&p.user_id!==userId&&managementTarget===p.user_id&&<div className="player-management"><button className="management-transfer" disabled={busy||!p.is_connected} onClick={()=>transferRoomHost(p.user_id)}><Crown size={12}/> Transfer host</button><button className="management-kick" disabled={busy} onClick={()=>kickRoomPlayer(p.user_id)}><LogOut size={12}/> Kick player</button></div>}</div>)}<div className="players-note">{players.length<2?'Waiting for friends to join…':`${players.filter(p=>p.is_connected).length} players connected`}</div></aside></div>
      <p className="demo-warning">Live multiplayer lobby · Server-timed phases · Private selections · Anonymous player sessions</p>
    </section>}
    <footer><span>MEMORY POKER © 2026</span><span>PLAY SHARP. TRUST YOUR MEMORY.</span></footer>
  </main>
}
function PlayingCard({card}:{card:Card}) { return <span className={`playing-card ${card.red?'red':''}`}><span>{card.rank}</span><strong>{card.suit}</strong></span> }
