import { createClient } from "npm:@supabase/supabase-js@2";
const corsHeaders={ "Access-Control-Allow-Origin":"*", "Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods":"POST, OPTIONS" };
function response(body:unknown,status=200){return new Response(JSON.stringify(body),{status,headers:{...corsHeaders,"Content-Type":"application/json; charset=utf-8"}});}
function toHex(bytes:Uint8Array){return [...bytes].map(x=>x.toString(16).padStart(2,"0")).join("");}
async function hmac(keyBytes:Uint8Array,data:string){const key=await crypto.subtle.importKey("raw",keyBytes,{name:"HMAC",hash:"SHA-256"},false,["sign"]);return new Uint8Array(await crypto.subtle.sign("HMAC",key,new TextEncoder().encode(data)));}
async function verifyInitData(initData:string,botToken:string):Promise<Record<string,string>|null>{
 if(!initData||initData.length>8192)return null;
 const params=new URLSearchParams(initData),hash=params.get("hash")??"";
 if(!/^[a-f0-9]{64}$/i.test(hash))return null;
 const authDate=Number(params.get("auth_date")),now=Math.floor(Date.now()/1000);
 if(!Number.isInteger(authDate)||authDate>now+60||now-authDate>86400)return null;
 const check=[...params.entries()].filter(([k])=>k!=="hash").sort(([a],[b])=>a<b?-1:a>b?1:0).map(([k,v])=>k+"="+v).join("\n");
 const secret=await hmac(new TextEncoder().encode("WebAppData"),botToken);
 const calculated=toHex(await hmac(secret,check));
 const a=new TextEncoder().encode(calculated),b=new TextEncoder().encode(hash.toLowerCase());
 if(a.length!==b.length)return null;let mismatch=0;for(let i=0;i<a.length;i++)mismatch|=a[i]^b[i];
 return mismatch===0?Object.fromEntries(params.entries()):null;
}
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:corsHeaders});
 if(req.method!=="POST")return response({error:"Method not allowed"},405);
 const url=Deno.env.get("SUPABASE_URL"),serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),botToken=Deno.env.get("TELEGRAM_BOT_TOKEN");
 if(!url||!serviceKey||!botToken)return response({error:"Server configuration is incomplete"},500);
 let body:{initData?:string;action?:string;sku?:string;requestId?:string;level?:number;moves?:unknown;extraTube?:boolean;blockId?:string;rewardKey?:string;sessionId?:string;};
 try{body=await req.json();}catch{return response({error:"Invalid JSON"},400);}
 const verified=await verifyInitData(body.initData??"",botToken);
 if(!verified)return response({error:"Telegram authorization data is invalid or expired"},401);
 let user:{id?:number};try{user=JSON.parse(verified.user??"null");}catch{return response({error:"Invalid Telegram user"},401);}
 if(!user||typeof user.id!=="number"||!Number.isSafeInteger(user.id)||user.id<=0)return response({error:"Telegram user ID is missing"},401);
 const db=createClient(url,serviceKey,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:player,error:playerError}=await db.from("players").select("id,vip_expires_at").eq("telegram_id",String(user.id)).maybeSingle();
 if(playerError||!player)return response({error:"Player profile not found"},404);
 if(body.action==="status"){
   const [{data:inventory,error:invError},{data:progress,error:progressError}]=await Promise.all([
     db.rpc("get_aquariva_inventory",{p_player_id:player.id}),
     db.from("player_progress").select("current_level,best_level,aqua_coins").eq("player_id",player.id).single()
   ]);
   const {data:hintStatus,error:hintStatusError}=await db.rpc("get_aquariva_hint_status",{p_player_id:player.id});
   if(invError||progressError||hintStatusError||!progress)return response({error:"Unable to load shop"},500);
   const vipExpiresAt=player.vip_expires_at??null;
   return response({ok:true,inventory,progress,hintStatus,vipExpiresAt,vipActive:!!vipExpiresAt&&new Date(vipExpiresAt).getTime()>Date.now()});
 }
 if(body.action==="claim_vip_tool"){
   const rewardKey=String(body.rewardKey??"");
   if(!["hint","extra_tube","small_tube","mix","undo"].includes(rewardKey)||typeof body.requestId!=="string"||!UUID.test(body.requestId))return response({error:"Invalid VIP reward claim"},400);
   const {data,error}=await db.rpc("claim_aquariva_vip_tool",{p_player_id:player.id,p_reward_key:rewardKey,p_request_id:body.requestId});
   if(error){if(error.message.includes("Active VIP"))return response({error:"Активный VIP не найден"},403);if(error.message.includes("Extra tube is already active"))return response({error:"Дополнительная колба уже активна"},409);return response({error:"Не удалось выдать VIP-награду"},409);}
   return response({ok:true,vip:true,rewardKey,inventory:data?.inventory??{}});
 }
 if(body.action==="purchase"){
   if(["hint_1","hint_5","hint_10","extra_tube_1","small_tube_1"].includes(body.sku??""))return response({error:"Игровые помощники доступны только за Rewarded-рекламу на игровом поле"},409);
   if(typeof body.sku!=="string"||typeof body.requestId!=="string"||!/^[0-9a-f-]{36}$/i.test(body.requestId))return response({error:"Invalid purchase request"},400);
   const {data,error}=await db.rpc("purchase_aquariva_item",{p_player_id:player.id,p_sku:body.sku,p_request_id:body.requestId});
   if(error){if(error.message.includes("Insufficient Aqua Coins"))return response({error:"Insufficient Aqua Coins"},409);return response({error:"Purchase failed"},400);}
   const {data:progress,error:progressError}=await db.from("player_progress").select("current_level,best_level,aqua_coins").eq("player_id",player.id).single();
   if(progressError||!progress)return response({error:"Unable to refresh balance"},500);
   return response({ok:true,purchase:data,inventory:data.inventory,progress});
 }
 if(body.action==="activate_extra_tube"||body.action==="use_small_tube"||body.action==="use_hint")return response({error:"Игровые помощники можно использовать только после подтверждённой Rewarded-рекламы"},409);
 if(body.action==="consume_rewarded_tool"){
  const rewardKey=body.rewardKey??"",sessionId=body.sessionId??"";
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(sessionId)||!["hint","extra_tube","small_tube","mix","undo"].includes(rewardKey))return response({error:"Invalid rewarded tool grant"},400);
  const {data:grant,error}=await db.rpc("consume_aquariva_rewarded_tool",{p_player_id:player.id,p_session_id:sessionId,p_reward_key:rewardKey});
  if(error){console.error("Rewarded tool consumption failed:",error.message);return response({error:"Награда не подтверждена или уже использована"},409);}
  return response({ok:true,rewardKey,inventory:grant.inventory});
 }
 if(body.action==="activate_extra_tube"){
   const {data,error}=await db.rpc("activate_aquariva_extra_tube",{p_player_id:player.id});
   if(error){if(error.message.includes("No extra tubes available"))return response({error:"No extra tubes available"},409);if(error.message.includes("already active"))return response({error:"Extra tube is already active"},409);return response({error:"Unable to activate extra tube"},500);}
   const {data:progress,error:progressError}=await db.from("player_progress").select("current_level,best_level,aqua_coins").eq("player_id",player.id).single();
   if(progressError||!progress)return response({error:"Unable to refresh progress"},500);
   return response({ok:true,inventory:data,progress});
 }
 if(body.action==="use_small_tube"){
   const {data:inventory,error}=await db.rpc("consume_aquariva_small_tube",{p_player_id:player.id});
   if(error){if(error.message.includes("No small tubes available"))return response({error:"No small tubes available"},409);return response({error:"Unable to use small tube"},500);}
   return response({ok:true,inventory});
 }
 if(body.action==="use_hint"){
   const level=Number(body.level);
   const {data:progress,error:progressError}=await db.from("player_progress").select("current_level").eq("player_id",player.id).single();
   if(progressError||!progress)return response({error:"Player progress not found"},404);
   if(level!==Number(progress.current_level))return response({error:"Level is not current"},409);
   const {data:inventory,error}=await db.rpc("consume_aquariva_hint",{p_player_id:player.id});
   if(error){if(error.message.includes("No hints available"))return response({error:"No hints available"},409);return response({error:"Unable to use hint"},500);}
   return response({ok:true,inventory});
 }
 if(body.action==="start_ad_session"){
  if(player.vip_expires_at&&new Date(player.vip_expires_at).getTime()>Date.now())return response({error:"VIP активен: реклама для этого аккаунта отключена"},403);
  if(typeof body.requestId!=="string"||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(body.requestId)||!["hint","extra_tube","small_tube","mix","undo"].includes(body.rewardKey??""))return response({error:"Invalid rewarded ad session"},400);
  const {data:session,error}=await db.rpc("start_aquariva_rewarded_ad_session",{p_player_id:player.id,p_request_id:body.requestId,p_reward_key:body.rewardKey});
  if(error){
   console.error("Rewarded session start failed:",error.message);
   if(error.message.includes("Another rewarded action is already awaiting confirmation"))return response({error:"Another rewarded action is already awaiting confirmation",code:"REWARDED_SESSION_BUSY"},409);
   return response({error:"Не удалось начать проверку рекламы"},409);
  }
  return response({ok:true,session});
 }
 if(body.action==="extend_ad_session"){
  const sessionId=body.sessionId??"";
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(sessionId))return response({error:"Invalid rewarded ad session"},400);
  const {data:expiresAt,error}=await db.rpc("extend_aquariva_rewarded_ad_session",{p_player_id:player.id,p_session_id:sessionId});
  if(error){console.error("Rewarded session extension failed:",error.message);return response({error:"Rewarded ad session expired. Try again."},409);}
  return response({ok:true,expiresAt});
 }
 if(body.action==="cancel_ad_session"){
  const sessionId=body.sessionId??"";
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(sessionId))return response({error:"Invalid rewarded ad session"},400);
  const {data:cancelled,error}=await db.rpc("cancel_aquariva_rewarded_ad_session",{p_player_id:player.id,p_session_id:sessionId});
  if(error){console.error("Rewarded session cancellation failed:",error.message);return response({error:"Не удалось закрыть рекламную сессию"},409);}
  return response({ok:true,cancelled:!!cancelled});
 }
 if(body.action==="ad_session_status"){
   if(typeof body.sessionId!=="string"||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(body.sessionId))return response({error:"Invalid rewarded ad session"},400);
   const {data:session,error}=await db.rpc("get_aquariva_rewarded_ad_session",{p_player_id:player.id,p_session_id:body.sessionId});
   if(error)return response({error:"Не удалось проверить награду"},404);
   const [{data:hintStatus},{data:inventory}]=await Promise.all([
    db.rpc("get_aquariva_hint_status",{p_player_id:player.id}),
    db.rpc("get_aquariva_inventory",{p_player_id:player.id})
   ]);
   return response({ok:true,session,hintStatus,inventory});
 }
 if(body.action==="claim_daily_hint")return response({error:"Подсказка выдаётся только после Rewarded-рекламы на игровом поле"},409);
 if(body.action==="claim_daily_hint"){
   const {data:claim,error}=await db.rpc("claim_aquariva_daily_hint",{p_player_id:player.id});
   if(error){if(error.message.includes("Daily free hint is disabled"))return response({error:"Бесплатная подсказка отключена"},409);return response({error:"Не удалось получить ежедневную подсказку"},400);}
   const {data:hintStatus}=await db.rpc("get_aquariva_hint_status",{p_player_id:player.id});
   return response({ok:true,inventory:claim,hintStatus});
 }
 if(body.action==="hint_status"){
   const {data:hintStatus,error}=await db.rpc("get_aquariva_hint_status",{p_player_id:player.id});
   if(error)return response({error:"Unable to load hint status"},500);
   return response({ok:true,hintStatus});
 }
 return response({error:"Unknown shop action"},400);
});