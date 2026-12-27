import { createClient } from "npm:@supabase/supabase-js@2";
const cors={ "Access-Control-Allow-Origin":"*", "Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods":"POST, OPTIONS" };
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json; charset=utf-8"}});
const enc=new TextEncoder();
const hex=(b:Uint8Array)=>[...b].map(x=>x.toString(16).padStart(2,"0")).join("");
async function hmac(keyBytes:Uint8Array,data:string){const key=await crypto.subtle.importKey("raw",keyBytes,{name:"HMAC",hash:"SHA-256"},false,["sign"]);return new Uint8Array(await crypto.subtle.sign("HMAC",key,enc.encode(data)));}
async function verify(initData:string,token:string):Promise<Record<string,string>|null>{
 if(!initData||initData.length>8192)return null;
 const p=new URLSearchParams(initData),hash=p.get("hash")??"";
 if(!/^[a-f0-9]{64}$/i.test(hash))return null;
 const date=Number(p.get("auth_date")),now=Math.floor(Date.now()/1000);
 if(!Number.isInteger(date)||date>now+60||now-date>86400)return null;
 const check=[...p.entries()].filter(([k])=>k!=="hash").sort(([a],[b])=>a<b?-1:a>b?1:0).map(([k,v])=>k+"="+v).join("\n");
 const secret=await hmac(enc.encode("WebAppData"),token),actual=hex(await hmac(secret,check));
 const a=enc.encode(actual),b=enc.encode(hash.toLowerCase());if(a.length!==b.length)return null;
 let diff=0;for(let i=0;i<a.length;i++)diff|=a[i]^b[i];return diff===0?Object.fromEntries(p.entries()):null;
}
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const url=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),token=Deno.env.get("TELEGRAM_BOT_TOKEN");
 if(!url||!key||!token)return reply({error:"Server configuration is incomplete"},500);
 let body:Record<string,unknown>;
 try{body=await req.json()}catch{return reply({error:"Invalid JSON"},400)}
 const verified=await verify(String(body.initData??""),token);if(!verified)return reply({error:"Telegram authorization data is invalid or expired"},401);
 let user:{id?:number};try{user=JSON.parse(verified.user??"null")}catch{return reply({error:"Invalid Telegram user"},401)}
 if(!user||!Number.isSafeInteger(user.id)||!user.id||user.id<=0)return reply({error:"Telegram user ID is missing"},401);
 const db=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:player,error:pe}=await db.from("players").select("id,vip_expires_at").eq("telegram_id",String(user.id)).maybeSingle();
 if(pe||!player)return reply({error:"Player profile not found"},404);
 const progress=async()=>{const {data,error}=await db.from("player_progress").select("current_level,best_level,aqua_coins,stars_balance").eq("player_id",player.id).single();if(error||!data)throw new Error("Progress unavailable");return data};
 const chestRows=async()=>{const {data,error}=await db.from("aquariva_chests").select("id,chest_type,status,opened_at,ready_at,reward_coins,reward_stars,created_at").eq("player_id",player.id).in("status",["stored","opening"]).order("created_at",{ascending:true});if(error)throw error;return data??[]};
 const pendingChest=async()=>{const {data,error}=await db.from("aquariva_chests").select("id,chest_type,status,created_at").eq("player_id",player.id).eq("status","pending").maybeSingle();if(error)throw error;if(!data)return null;
  const {data:slots,error:se}=await db.from("player_inventory").select("item_key").eq("player_id",player.id).like("item_key","cosmetic_chest_slot_%").gt("quantity",0);
  if(se)throw se;const capacity=Math.min(9,Math.max(2,...(slots??[]).map((x:any)=>Number(String(x.item_key).split("_").at(-1))||2)));
  const {data:p,error:pr}=await db.from("player_progress").select("aqua_coins").eq("player_id",player.id).single();if(pr)throw pr;
  return {...data,occupied:(await chestRows()).length,capacity,pending:true,burned:false,slotPrice:100*Math.pow(2,capacity-2),canBuy:capacity<9&&Number(p.aqua_coins)>=100*Math.pow(2,capacity-2)};
 };
 try{
  if(body.action==="status"){
   const [{data:inventory,error:ie},{data:cosmetics,error:cosError},p,chests,pending]=await Promise.all([
    db.rpc("get_aquariva_inventory",{p_player_id:player.id}),
    db.from("player_inventory").select("item_key").eq("player_id",player.id).like("item_key","cosmetic_%").gt("quantity",0),
    progress(),chestRows(),pendingChest()
   ]);
   if(ie||cosError)throw new Error("Unable to load economy state");
   const vipExpiresAt=player.vip_expires_at??null;
   return reply({ok:true,chests,cosmetics:(cosmetics??[]).map((x:any)=>x.item_key),progress:p,inventory,pendingChest:pending,vipExpiresAt,vipActive:!!vipExpiresAt&&new Date(vipExpiresAt).getTime()>Date.now()});
  }
  if(body.action==="spend"){
   if(!Number.isInteger(body.amount)||Number(body.amount)<1||Number(body.amount)>100000||typeof body.reason!=="string"||!/^[a-z0-9_:-]{1,64}$/i.test(body.reason)||typeof body.requestId!=="string"||!UUID.test(body.requestId))return reply({error:"Invalid spend request"},400);
   const {data,error}=await db.rpc("spend_aquariva_coins",{p_player_id:player.id,p_amount:body.amount,p_reason:body.reason,p_idempotency_key:body.requestId});
   if(error){if(error.message.includes("Insufficient Aqua Coins"))return reply({error:"Insufficient Aqua Coins"},409);throw error}
   return reply({ok:true,spend:data,progress:await progress()});
  }
  if(body.action==="purchase_cosmetic"){
   if(typeof body.itemKey!=="string"||typeof body.requestId!=="string"||!UUID.test(body.requestId))return reply({error:"Invalid cosmetic purchase"},400);
   const suppliedCost=Number.isInteger(body.cost)?Number(body.cost):150;
   const {data,error}=await db.rpc("purchase_aquariva_cosmetic",{p_player_id:player.id,p_item_key:body.itemKey,p_cost:suppliedCost,p_request_id:body.requestId});
   if(error){if(error.message.includes("Insufficient Aqua Coins"))return reply({error:"Insufficient Aqua Coins"},409);if(error.message.includes("already owned"))return reply({error:"Item already owned"},409);return reply({error:"Cosmetic purchase failed"},400);}
   return reply({ok:true,purchase:data,progress:await progress()});
  }
  if(body.action==="resolve_chest"){
   if(typeof body.chestId!=="string"||!UUID.test(body.chestId)||!["buy_slot","discard"].includes(String(body.decision))||typeof body.requestId!=="string"||!UUID.test(body.requestId))return reply({error:"Invalid pending chest decision"},400);
   const {data,error}=await db.rpc("resolve_aquariva_pending_chest",{p_player_id:player.id,p_chest_id:body.chestId,p_decision:body.decision,p_request_id:body.requestId});
   if(error){if(error.message.includes("Insufficient Aqua Coins"))return reply({error:"Insufficient Aqua Coins"},409);if(error.message.includes("Maximum chest storage"))return reply({error:"Maximum chest storage reached"},409);if(error.message.includes("Pending chest not found"))return reply({error:"Pending chest not found"},404);throw error;}
   return reply({ok:true,resolve:data,progress:await progress(),chests:await chestRows(),cosmetics:(await db.from("player_inventory").select("item_key").eq("player_id",player.id).like("item_key","cosmetic_%").gt("quantity",0)).data?.map((x:any)=>x.item_key)??[],pendingChest:null,burned:data?.burned===true});
  }
  if(body.action==="start_chest"){
   if(typeof body.chestId!=="string"||!UUID.test(body.chestId))return reply({error:"Chest ID required"},400);
   const {data,error}=await db.rpc("start_aquariva_chest",{p_player_id:player.id,p_chest_id:body.chestId});
   if(error)return reply({error:error.message.includes("Another chest")?"Another chest is already opening":"Unable to start chest"},409);
   return reply({ok:true,chest:data,chests:await chestRows()});
  }
  if(body.action==="claim_chest"){
   if(typeof body.chestId!=="string"||!UUID.test(body.chestId))return reply({error:"Chest ID required"},400);
   const {data,error}=await db.rpc("claim_aquariva_chest",{p_player_id:player.id,p_chest_id:body.chestId});
   if(error)return reply({error:error.message.includes("not ready")?"Chest is not ready":"Unable to claim chest"},409);
   return reply({ok:true,claim:data,chests:await chestRows(),progress:await progress()});
  }
  return reply({error:"Unknown economy action"},400);
 }catch(error){console.error("AquaRiva economy error",error);return reply({error:"Economy operation failed"},500)}
});