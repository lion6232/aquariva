import { createClient } from "npm:@supabase/supabase-js@2";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type, x-aquariva-admin-secret","Access-Control-Allow-Methods":"POST, OPTIONS"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store"}});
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
function sameSecret(a:string,b:string){const x=enc.encode(a),y=enc.encode(b);if(x.length!==y.length)return false;let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;}
async function notifyAdmin(token:string,chatId:string,text:string){
 const r=await fetch("https://api.telegram.org/bot"+token+"/sendMessage",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({chat_id:chatId,text,disable_web_page_preview:true})});
 if(!r.ok)throw new Error("Telegram admin notification failed: "+r.status);
}
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const url=Deno.env.get("SUPABASE_URL"),serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),botToken=Deno.env.get("TELEGRAM_BOT_TOKEN"),adminSecret=Deno.env.get("AQUARIVA_SETUP_SECRET");
 if(!url||!serviceKey||!botToken||!adminSecret)return reply({error:"Server configuration is incomplete"},500);
 let body:Record<string,unknown>;try{body=await req.json()}catch{return reply({error:"Invalid JSON"},400)}
 const db=createClient(url,serviceKey,{auth:{persistSession:false,autoRefreshToken:false}});
 const action=String(body.action??"");
 if(action.startsWith("admin_")){
  if(!sameSecret(req.headers.get("x-aquariva-admin-secret")??"",adminSecret))return reply({error:"Unauthorized"},401);
  const requestId=String(body.requestId??"");
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(requestId))return reply({error:"Invalid request ID"},400);
  const operation=action==="admin_approve"?"approve":action==="admin_reject"?"reject":action==="admin_sent"?"sent":"";
  if(!operation)return reply({error:"Unknown admin action"},400);
  const {data,error}=await db.rpc("manage_aquariva_gift_request",{p_request_id:requestId,p_action:operation,p_payout_reference:body.payoutReference??null,p_admin_note:body.note??null});
  if(error)return reply({error:error.message},409);
  return reply({ok:true,result:data});
 }
 const verified=await verify(String(body.initData??""),botToken);
 if(!verified)return reply({error:"Telegram authorization data is invalid or expired"},401);
 let user:{id?:number;username?:string;first_name?:string;last_name?:string};
 try{user=JSON.parse(verified.user??"null")}catch{return reply({error:"Invalid Telegram user"},401)}
 if(!user||!Number.isSafeInteger(user.id)||!user.id||user.id<=0)return reply({error:"Telegram user ID is missing"},401);
 const {data:player,error:playerError}=await db.from("players").select("id,telegram_id,username,display_name").eq("telegram_id",String(user.id)).maybeSingle();
 if(playerError||!player)return reply({error:"Player profile not found"},404);
 if(action==="list"){
  const {data,error}=await db.rpc("get_aquariva_gift_requests",{p_player_id:player.id});
  if(error)return reply({error:"Unable to load gift requests"},500);
  return reply({ok:true,requests:data??[]});
 }
 if(action==="cancel"){
  const requestId=String(body.requestId??"");
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(requestId))return reply({error:"Invalid request ID"},400);
  const {data,error}=await db.rpc("cancel_aquariva_gift_request",{p_player_id:player.id,p_request_id:requestId});
  if(error)return reply({error:error.message},409);
  return reply({ok:true,result:data});
 }
 if(action==="create"){
  const amount=Number(body.starsAmount);
  if(!Number.isInteger(amount)||amount<50||amount>100000)return reply({error:"Gift request must be at least 50 Aqua Stars"},400);
  const requestId=String(body.requestId??"");
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(requestId))return reply({error:"Invalid request ID"},400);
  const {data,error}=await db.rpc("create_aquariva_gift_request",{p_player_id:player.id,p_request_id:requestId,p_stars_amount:amount});
  if(error)return reply({error:error.message},409);
  const chatId=Deno.env.get("AQUARIVA_ADMIN_CHAT_ID");
  let notified=false;
  if(chatId&&!data?.duplicate){
   const who=player.username?"@"+player.username:(player.display_name??"Игрок");
   const message="AquaRiva: новая заявка на подарок\nИгрок: "+who+"\nTelegram ID: "+player.telegram_id+"\nСумма: "+amount+" Aqua Stars\nОценка резерва: $"+Number(data.amount_usd).toFixed(2)+"\nRequest ID: "+data.request_id+"\nДата: "+new Date().toISOString();
   try{await notifyAdmin(botToken,chatId,message);notified=true}catch(e){console.error("Gift request notification failed",e)}
  }
  return reply({ok:true,request:data,adminNotified:notified});
 }
 return reply({error:"Unknown action"},400);
});
