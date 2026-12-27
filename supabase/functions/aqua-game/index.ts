import { createClient } from "npm:@supabase/supabase-js@2";
import { createLevelWithSolution, getLevelCapacity } from "./_shared/game.ts";
import { REFERENCE_LEVELS } from "./_shared/reference-levels-flat.ts";

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json; charset=utf-8" } });
const enc = new TextEncoder();
function hex(bytes: Uint8Array) { return [...bytes].map(x => x.toString(16).padStart(2, "0")).join(""); }
async function hmac(keyBytes: Uint8Array, data: string) {
  const key = await crypto.subtle.importKey("raw", keyBytes, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(data)));
}
async function verifyInitData(initData: string, botToken: string): Promise<Record<string, string> | null> {
  if (!initData || initData.length > 8192) return null;
  const params = new URLSearchParams(initData), received = params.get("hash") ?? "";
  if (!/^[a-f0-9]{64}$/i.test(received)) return null;
  const authDate = Number(params.get("auth_date")), now = Math.floor(Date.now() / 1000);
  if (!Number.isInteger(authDate) || authDate > now + 60 || now - authDate > 86400) return null;
  const check = [...params.entries()].filter(([k]) => k !== "hash").sort(([a],[b]) => a < b ? -1 : a > b ? 1 : 0).map(([k,v]) => k + "=" + v).join("\n");
  const secret = await hmac(enc.encode("WebAppData"), botToken), calculated = hex(await hmac(secret, check));
  const a = enc.encode(calculated), b = enc.encode(received.toLowerCase());
  if (a.length !== b.length) return null;
  let diff = 0; for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0 ? Object.fromEntries(params.entries()) : null;
}

type Board = number[][];
type Mechanics = { curtain?: number; ice?: number; lock?: [number, number]; cork?: [number, number]; tiny?: number };
const tier = (level: number) => level >= 10 && level % 10 === 0 ? 2 : level >= 10 && level % 5 === 0 ? 1 : 0;
function colorCount(level: number) {
  let n = [1,4,9,21,51,151,501,2001].filter(x => level >= x).length + 2;
  if (tier(level)) n += tier(level); else if (level > 10 && level % 5 === 1) n -= 1;
  return Math.max(3, Math.min(n, 11));
}
function mechanics(level: number): string[] {
  const available: [string, number][] = [["ice",30],["lock",75],["cork",150],["tiny",300]].filter(x => level >= x[1]) as [string,number][];
  const first = available.find(x => x[1] === level);
  let list = first ? [first[0]] : available.length && level % 2 === 0 ? [available[(level / 2) % available.length][0]] : [];
  if (level >= 500 && tier(level) && !first) { const k = level % available.length; list = [available[k][0], available[(k + 1 + ((level / 5 | 0) % 2)) % available.length][0]]; }
  if (!list.length && level >= 8 && (tier(level) || level % 3 === 2)) list = ["curtain"];
  return list;
}
const topRun = (b: number[]) => { if (!b.length) return 0; let n=0, c=b[b.length-1]; for(let i=b.length-1;i>=0&&b[i]===c;i--) n++; return n; };
const done = (b: number[], levelCapacity = 4) => b.length === levelCapacity && topRun(b) === levelCapacity;
const solved = (b: Board, levelCapacity = 4) => b.every(t => !t.length || done(t, levelCapacity));
function capacity(index: number, m: Mechanics, extra: Map<number,number>, levelCapacity = 4) { return extra.get(index) ?? (m.tiny === index ? 2 : levelCapacity); }
function can(a: number[], b: number[], cap: number) { return a.length > 0 && b.length < cap && (!b.length || a[a.length-1] === b[b.length-1]); }
function blocked(b: Board, i: number, turn: number, m: Mechanics) {
  const got = (c?: number) => b.some(t => done(t) && (c === undefined || t[0] === c));
  if (m.curtain === i && !got()) return true;
  if (m.ice === i && turn < 5) return true;
  if (m.lock && m.lock[0] === i && !got(m.lock[1])) return true;
  return false;
}
function corkOK(b: Board, from: number, to: number, m: Mechanics) { return !(m.cork && m.cork[0] === to && b[from][b[from].length-1] !== m.cork[1]); }
function pour(b: Board, from: number, to: number, m: Mechanics, extra: Map<number,number>, levelCapacity = 4) {
  const n = Math.min(topRun(b[from]), capacity(to,m,extra,levelCapacity)-b[to].length);
  for(let i=0;i<n;i++) b[to].push(b[from].pop()!);
}
function findSolution(start: Board, m: Mechanics, turn: number) {
  const seen = new Set<string>(); let nodes = 0;
  const dfs = (b: Board, t: number): boolean => {
    if (solved(b)) return true;
    const fixed = [m.curtain,m.ice,m.lock?.[0],m.cork?.[0],m.tiny,-1].map(x => (b[x as number] || []).join(".")).join("/");
    const key = (m.ice === undefined ? "" : Math.min(t,5)) + "/" + fixed + "/" + b.map(x=>x.join(".")).sort().join("|");
    if (seen.has(key) || ++nodes > 30000) return false; seen.add(key);
    for (const full of [1,0]) for (let i=0;i<b.length;i++) for(let j=0;j<b.length;j++) {
      if ((!b[j].length) === !!full) continue;
      if (i===j || blocked(b,i,t,m) || blocked(b,j,t,m) || !can(b[i],b[j],capacity(j,m,new Map())) || !corkOK(b,i,j,m) || (capacity(i,m,new Map())===4 && !b[j].length && topRun(b[i])===b[i].length)) continue;
      const next=b.map(x=>x.slice()); pour(next,i,j,m,new Map());
      if (dfs(next,t+1)) return true;
    }
    return false;
  };
  return dfs(start,turn);
}
function createAquaLevelV2(level: number): { board: Board; mechanics: Mechanics; capacity: number; colorCount: number } {
  // Must mirror public/index.html generate(level) byte-for-byte for non-reference levels.
  const safe = Math.max(1, Math.floor(level));
  const capacity = (Math.floor((safe - 2597) / 3) % 4 === 3) ? 8 : 6;
  const colorCount = Math.min(4 + Math.floor(Math.max(0, safe - 2597) / 24), 12);
  const board: Board = Array.from({ length: colorCount }, (_, i) => Array(capacity).fill(i));
  board.push([], []);
  let seed = (safe * 2654435761) >>> 0;
  const random = () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 4294967296; };
  const reverseMoves: { from: number; to: number }[] = [];
  const targetSteps = Math.min(30 + Math.floor(Math.max(0, safe - 2597) / 6), 180);
  for (let step = 0; step < targetSteps; step++) {
    const candidates: { source: number; destination: number; amount: number }[] = [];
    for (let destination = 0; destination < board.length; destination++) {
      const dest = board[destination];
      if (!dest.length) continue;
      const color = dest[dest.length - 1];
      let runCount = 0;
      for (let i = dest.length - 1; i >= 0 && dest[i] === color; i--) runCount++;
      for (let source = 0; source < board.length; source++) {
        if (source === destination) continue;
        const src = board[source];
        if (src.length >= capacity || (src.length > 0 && src[src.length - 1] === color)) continue;
        const previous = reverseMoves[reverseMoves.length - 1];
        if (previous && previous.from === destination && previous.to === source) continue;
        const reversibleRun = runCount === dest.length ? runCount : runCount - 1;
        const maxAmount = Math.min(reversibleRun, capacity - src.length);
        for (let amount = 1; amount <= maxAmount; amount++) candidates.push({ source, destination, amount });
      }
    }
    if (!candidates.length) break;
    const choice = candidates[Math.floor(random() * candidates.length)];
    for (let unit = 0; unit < choice.amount; unit++) board[choice.source].push(board[choice.destination].pop()!);
    reverseMoves.push({ from: choice.source, to: choice.destination });
  }
  const solution = reverseMoves.reverse();
  const check = board.map(tube => tube.slice());
  for (const move of solution) {
    const from = check[move.from], to = check[move.to];
    if (!from.length || to.length >= capacity || (to.length && to[to.length - 1] !== from[from.length - 1])) {
      throw new Error("AquaRiva V2 generator produced an invalid reverse move");
    }
    let runCount = 0;
    for (let i = from.length - 1; i >= 0 && from[i] === from[from.length - 1]; i--) runCount++;
    const amount = Math.min(runCount, capacity - to.length);
    for (let i = 0; i < amount; i++) to.push(from.pop()!);
  }
  if (!check.every(tube => !tube.length || (tube.length === capacity && tube.every(color => color === tube[0])))) {
    throw new Error("AquaRiva V2 generated level is not solvable");
  }
  return { board, mechanics: {}, capacity, colorCount };
}

function createLegacyAquaLevel(level: number): { board: Board; mechanics: Mechanics; capacity: number; colorCount: number } {
  const reference = REFERENCE_LEVELS[level - 1];
  if (level >= 1796 && level <= 2596 && reference) {
    const [levelCapacity, encodedTubes] = reference;
    const records = typeof encodedTubes === "string" ? encodedTubes.split(".") : encodedTubes;
    const board = records.map(tube => [...tube].reverse().filter(c => c !== "0").map(c => parseInt(c, 36) - 1));
    const colorLimit = Math.max(...board.flat()) + 1;
    return { board, mechanics: {}, capacity: levelCapacity, colorCount: colorLimit };
  }
  let seed = level * 7919 + 17;
  const random = () => (seed = (seed * 48271) % 2147483647) / 2147483647;
  const n = colorCount(level), list = mechanics(level);
  for (let tries=0; tries<1000; tries++) {
    const units: number[] = []; for(let c=0;c<n;c++) units.push(c,c,c,c);
    for(let i=units.length-1;i;i--){const j=Math.floor(random()*(i+1));[units[i],units[j]]=[units[j],units[i]];}
    const board: Board=[]; for(let c=0;c<n;c++) board.push(units.slice(c*4,c*4+4)); board.push([],[]);
    const m: Mechanics = {}, has=(x:string)=>tries<200&&list.includes(x);
    const colorNot=(tube:number[])=>[...Array(n).keys()].find(c=>!tube.includes(c));
    if(has("curtain"))m.curtain=0;
    if(has("ice"))m.ice=1;
    if(has("lock"))m.lock=[2,colorNot(board[2])!];
    if(has("cork"))m.cork=[n,(level*7)%n];
    if(has("tiny"))m.tiny=n+1;
    if(!solved(board,4)&&findSolution(board,m,0))return {board,mechanics:m,capacity:4,colorCount:n};
  }
  throw new Error("Unable to generate a solvable legacy AquaRiva level");
}

function verifyAquaLevelWithGenerator(level: number, rawMoves: unknown, rawExtras: unknown, generated: {board:Board;mechanics:Mechanics;capacity:number;colorCount:number}, rawInitialBoard?: unknown) {
  if (!Number.isInteger(level) || level < 1 || level > 10000 || !Array.isArray(rawMoves) || rawMoves.length < 1 || rawMoves.length > 1000 || !Array.isArray(rawExtras) || rawExtras.length > 3) return null;
  let board=generated.board, m=generated.mechanics, levelCapacity=generated.capacity, colorLimit=generated.colorCount;
  if (rawInitialBoard !== undefined && rawInitialBoard !== null) {
    if (!Array.isArray(rawInitialBoard)) return null;
    const candidate = rawInitialBoard as unknown[];
    const normalized: Board = [];
    for (const tube of candidate) {
      if (!Array.isArray(tube)) return null;
      const values=tube.map(Number);
      if(values.some(color=>!Number.isInteger(color)||color<0||color>15)) return null;
      normalized.push(values);
    }
    const exact=JSON.stringify(normalized)===JSON.stringify(generated.board);
    if(!exact){
      // For early levels accept a persisted client board only after independently
      // validating its complete color inventory and replaying every submitted move.
      if(Number(level)>30 || Number(level)<1 || generated.mechanics.curtain!==undefined ||
         generated.mechanics.ice!==undefined || generated.mechanics.lock!==undefined ||
         generated.mechanics.cork!==undefined || generated.mechanics.tiny!==undefined) return null;
      const capacities=[4,6,8].filter(cap=>normalized.every(tube=>tube.length<=cap));
      const validCapacity=capacities.find(cap=>{
        const colors=[...new Set(normalized.flat())];
        if(!colors.length || colors.length>12) return false;
        const counts=new Map<number,number>();
        for(const tube of normalized) for(const color of tube) counts.set(color,(counts.get(color)||0)+1);
        return colors.length+2===normalized.length && colors.every(color=>counts.get(color)===cap) &&
          normalized.filter(tube=>tube.length===0).length>=2;
      });
      if(!validCapacity || normalized.filter(tube=>tube.length>0 && new Set(tube).size>1).length<1 ||
         solved(normalized,validCapacity)) return null;
      levelCapacity=validCapacity;
      colorLimit=Math.max(...normalized.flat())+1;
      board=normalized;
    }
  }
  const extras=new Map<number,number>();
  for(let i=0;i<rawExtras.length;i++){
    const x=rawExtras[i] as Record<string,unknown>;
    if(!x || !Number.isInteger(x.index) || ![2,levelCapacity].includes(Number(x.capacity)) || Number(x.index)!==board.length+i) return null;
    extras.set(Number(x.index),Number(x.capacity)); board.push([]);
  }
  let turn=0;
  for(const raw of rawMoves){
    if(!raw || typeof raw!=="object")return null;
    const mv=raw as Record<string,unknown>;
    if(mv.type==="mix"){
      if(!Array.isArray(mv.board)||mv.board.length!==board.length)return null;
      const next:Board=[];
      for(let i=0;i<mv.board.length;i++){
        const tube=mv.board[i];
        if(!Array.isArray(tube)||tube.length!==board[i].length||tube.length>capacity(i,m,extras,levelCapacity))return null;
        const normalized=tube.map(Number);
        if(normalized.some(color=>!Number.isInteger(color)||color<0||color>=colorLimit))return null;
        if((board[i].length===0||done(board[i],levelCapacity))&&JSON.stringify(normalized)!==JSON.stringify(board[i]))return null;
        next.push(normalized);
      }
      const counts=(state:Board)=>{const result=new Map<number,number>();for(const tube of state)for(const color of tube)result.set(color,(result.get(color)||0)+1);return [...result.entries()].sort((a,b)=>a[0]-b[0]).map(x=>x.join(":")).join("|")};
      if(counts(next)!==counts(board))return null;
      for(let i=0;i<board.length;i++)board[i]=next[i];
      continue;
    }
    const from=Number(mv.from),to=Number(mv.to);
    if(!Number.isInteger(from)||!Number.isInteger(to)||from<0||to<0||from>=board.length||to>=board.length||from===to)return null;
    if(blocked(board,from,turn,m)||blocked(board,to,turn,m)||!can(board[from],board[to],capacity(to,m,extras,levelCapacity))||!corkOK(board,from,to,m))return null;
    pour(board,from,to,m,extras,levelCapacity);turn++;
  }
  return solved(board,levelCapacity) ? { moveCount: rawMoves.filter(raw=>(raw as Record<string,unknown>)?.type!=="mix").length } : null;
}
function verifyAquaLevel(level:number,rawMoves:unknown,rawExtras:unknown,engineVersion=1,initialBoard?:unknown){
 const preferred=Number(engineVersion)>=2?createAquaLevelV2:createLegacyAquaLevel;
 const alternate=Number(engineVersion)>=2?createLegacyAquaLevel:createAquaLevelV2;
 for(const generate of [preferred,alternate]){
  try{
   const result=verifyAquaLevelWithGenerator(level,rawMoves,rawExtras,generate(level),initialBoard);
   if(result)return result;
  }catch(error){console.warn("AquaRiva completion verifier candidate rejected",String(error));}
 }
 return null;
}

Deno.serve(async req => {
  if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
  if(req.method!=="POST")return reply({error:"Method not allowed"},405);
  const url=Deno.env.get("SUPABASE_URL"), serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"), botToken=Deno.env.get("TELEGRAM_BOT_TOKEN");
  if(!url||!serviceKey||!botToken)return reply({error:"Server configuration is incomplete"},500);
  let body:{initData?:string;level?:number;moves?:unknown;extraTubes?:unknown;initialBoard?:unknown};
  try{body=await req.json();}catch{return reply({error:"Invalid JSON body"},400);}
  const verified=await verifyInitData(body.initData??"",botToken);
  if(!verified)return reply({error:"Telegram authorization data is invalid or expired"},401);
  let user:{id?:number};try{user=JSON.parse(verified.user??"null");}catch{return reply({error:"Invalid Telegram user"},401);}
  if(!user||typeof user.id!=="number"||!Number.isSafeInteger(user.id)||user.id<=0)return reply({error:"Telegram user ID is missing"},401);
  const validation=verifyAquaLevel(Number(body.level),body.moves,body.extraTubes??[],body.engineVersion,body.initialBoard);
  if(!validation)return reply({error:"Level completion could not be verified"},400);
  const db=createClient(url,serviceKey,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:player,error:playerError}=await db.from("players").select("id").eq("telegram_id",String(user.id)).maybeSingle();
  if(playerError||!player)return reply({error:"Player profile not found"},404);
  const level=Number(body.level);
  const {data:progressBefore,error:progressBeforeError}=await db.from("player_progress").select("current_level,reset_count").eq("player_id",player.id).single();
  if(progressBeforeError||!progressBefore)return reply({error:"Player progress not found"},404);
  if(level!==Number(progressBefore.current_level)){
    if(level<Number(progressBefore.current_level)){
      const {data:alreadyCompleted}=await db.from("level_completions").select("level_number").eq("player_id",player.id).eq("level_number",level).eq("reset_count",Number(progressBefore.reset_count)).maybeSingle();
      if(alreadyCompleted){
        const {data:latestProgress}=await db.from("player_progress").select("current_level,best_level,aqua_coins").eq("player_id",player.id).single();
        if(latestProgress)return reply({ok:true,awarded:false,duplicate:true,reward:0,achievementAwards:[],progress:latestProgress});
      }
    }
    return reply({error:"Complete levels in order",current_level:progressBefore.current_level},409);
  }
  const reward=tier(level)===2?10:tier(level)===1?40:25;
  const {data:awarded,error:awardError}=await db.rpc("award_aquariva_level",{p_player_id:player.id,p_level_number:level,p_moves:validation.moveCount,p_reward:reward});
  if(awardError){console.error("AquaRiva level award failed:",awardError.message);return reply({error:"Unable to record level completion"},500);}
  let achievementAwards:unknown[]=[];let chestDrop:unknown=null;
  if(awarded===true){
    const {error:activeTubeError}=await db.from("player_inventory").update({quantity:0,updated_at:new Date().toISOString()}).eq("player_id",player.id).eq("item_key","active_extra_tube").gt("quantity",0);
    if(activeTubeError)console.error("Active extra tube reset failed:",activeTubeError.message);
    const {data:achievements,error:achievementError}=await db.rpc("award_aquariva_achievements",{p_player_id:player.id});
    if(achievementError){console.error("AquaRiva achievements failed:",achievementError.message);return reply({error:"Level saved; achievement sync failed"},500);}
    achievementAwards=Array.isArray(achievements)?achievements:[];
    const {data:drop,error:dropError}=await db.rpc("award_aquariva_chest_drop",{p_player_id:player.id,p_completed_level:level});if(dropError){console.error("Chest drop failed:",dropError.message)}else chestDrop=drop;
  }
  const {data:progress,error:progressError}=await db.from("player_progress").select("current_level,best_level,aqua_coins").eq("player_id",player.id).single();
  if(progressError||!progress)return reply({error:"Unable to read updated progress"},500);
  return reply({ok:true,awarded:awarded===true,duplicate:awarded===false,reward:awarded===true?reward:0,achievementAwards,chestDrop,progress});
});
