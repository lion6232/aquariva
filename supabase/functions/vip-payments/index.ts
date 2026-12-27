import { createClient } from "npm:@supabase/supabase-js@2";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json; charset=utf-8"}});
const enc=new TextEncoder();
function hex(b:Uint8Array){return [...b].map(x=>x.toString(16).padStart(2,"0")).join("");}
async function hmac(key:Uint8Array,data:string){const k=await crypto.subtle.importKey("raw",key,{name:"HMAC",hash:"SHA-256"},false,["sign"]);return new Uint8Array(await crypto.subtle.sign("HMAC",k,enc.encode(data)));}
async function verifyInitData(data:string,token:string){
 if(!data||data.length>8192)return null;const p=new URLSearchParams(data),hash=p.get("hash")??"";
 if(!/^[a-f0-9]{64}$/i.test(hash))return null;
 const auth=Number(p.get("auth_date")),now=Math.floor(Date.now()/1000);if(!Number.isInteger(auth)||auth>now+60||now-auth>86400)return null;
 const check=[...p.entries()].filter(([k])=>k!=="hash").sort(([a],[b])=>a<b?-1:a>b?1:0).map(([k,v])=>k+"="+v).join("\n");
 const secret=await hmac(enc.encode("WebAppData"),token),actual=hex(await hmac(secret,check));
 return actual===hash.toLowerCase()?Object.fromEntries(p.entries()):null;
}
async function bot(token,method,body={}){const r=await fetch("https://api.telegram.org/bot"+token+"/"+method,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)});const d=await r.json();if(!r.ok||!d.ok)throw new Error(d.description||("Telegram "+method+" failed"));return d.result;}
async function webhookSecret(token){return hex(await hmac(enc.encode(token),"AquaRiva Telegram Stars webhook v1"));}
let webhookSetupPromise:Promise<void>|null=null;
async function ensureWebhook(token,url){
 if(webhookSetupPromise)return webhookSetupPromise;
 webhookSetupPromise=(async()=>{
  const info=await bot(token,"getWebhookInfo");
  if(info.url&&info.url!==url)throw new Error("У бота уже настроен другой webhook. Не меняю его автоматически, чтобы не сломать существующую интеграцию.");
  if(info.url===url)return;
  await bot(token,"setWebhook",{url,secret_token:await webhookSecret(token),allowed_updates:["message","pre_checkout_query"],drop_pending_updates:false});
 })();
 try{await webhookSetupPromise}catch(e){webhookSetupPromise=null;throw e}
}
Deno.serve(async req=>{
 const url=Deno.env.get("SUPABASE_URL"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),token=Deno.env.get("TELEGRAM_BOT_TOKEN");
 if(!url||!service||!token)return json({error:"Server configuration is incomplete"},500);
 const db=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const endpoint=url+"/functions/v1/vip-payments";
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return json({error:"Method not allowed"},405);
 if(new URL(req.url).pathname.endsWith("/vip-payments")&&req.headers.has("x-telegram-bot-api-secret-token")){
  const expected=await webhookSecret(token);
  if(req.headers.get("x-telegram-bot-api-secret-token")!==expected)return json({error:"Unauthorized webhook"},401);
  let update:any;try{update=await req.json()}catch{return json({error:"Invalid update"},400);}
  if(update.pre_checkout_query){
   const q=update.pre_checkout_query;
   const {data:o}=await db.from("vip_orders").select("telegram_id,amount,currency,status,expires_at").eq("invoice_payload",q.invoice_payload).maybeSingle();
   const valid=!!o&&String(o.telegram_id)===String(q.from?.id)&&o.amount===q.total_amount&&o.currency===q.currency&&o.status==="pending"&&new Date(o.expires_at).getTime()>Date.now();
   await bot(token,"answerPreCheckoutQuery",{pre_checkout_query_id:q.id,ok:valid,...(!valid?{error_message:"Счёт VIP недействителен или истёк. Создайте новый."}:{})});
   return json({ok:true});
  }
  const payment=update.message?.successful_payment;
  if(payment){
   const telegramId=Number(update.message?.from?.id);
   const {data,error}=await db.rpc("activate_aquariva_vip_payment",{p_payload:payment.invoice_payload,p_telegram_id:telegramId,p_currency:payment.currency,p_total_amount:payment.total_amount,p_charge_id:payment.telegram_payment_charge_id});
   if(error){console.error("VIP payment activation failed",error.message);return json({error:"Payment activation failed"},500);}
   return json({ok:true,data});
  }
  return json({ok:true});
 }
 let body:any;try{body=await req.json()}catch{return json({error:"Invalid JSON"},400);}
 const verified=await verifyInitData(body.initData??"",token);if(!verified)return json({error:"Telegram authorization data is invalid or expired"},401);
 let user:any;try{user=JSON.parse(verified.user??"null")}catch{return json({error:"Invalid Telegram user"},401);}
 if(!Number.isSafeInteger(user?.id)||user.id<=0)return json({error:"Telegram user ID is missing"},401);
 const {data:player,error:pe}=await db.from("players").select("id,vip_expires_at").eq("telegram_id",String(user.id)).maybeSingle();
 if(pe||!player)return json({error:"Player profile not found"},404);
 if(body.action==="create_invoice"){
  const plans:any={vip_7d:{amount:30,title:"VIP на 7 дней",description:"Доступ VIP в AquaRiva на 7 дней"},vip_30d:{amount:100,title:"VIP на 30 дней",description:"Доступ VIP в AquaRiva на 30 дней"}};
  const plan=plans[body.sku];if(!plan)return json({error:"Unknown VIP plan"},400);
  try{await ensureWebhook(token,endpoint)}catch(e){console.error("VIP webhook setup:",String(e));return json({error:String(e).replace(/^Error: /,"")},409);}
  const payload=crypto.randomUUID();
  const {data:order,error}=await db.from("vip_orders").insert({player_id:player.id,telegram_id:user.id,sku:body.sku,amount:plan.amount,currency:"XTR",invoice_payload:payload}).select("id").single();
  if(error)return json({error:"Unable to create VIP order"},500);
  try{
   const invoiceUrl=await bot(token,"createInvoiceLink",{title:plan.title,description:plan.description,payload, currency:"XTR",prices:[{label:plan.title,amount:plan.amount}]});
   return json({ok:true,orderId:order.id,invoiceUrl,amount:plan.amount});
  }catch(e){await db.from("vip_orders").update({status:"expired"}).eq("id",order.id);console.error("Invoice creation failed",String(e));return json({error:"Telegram не смог создать счёт"},502);}
 }
 if(body.action==="vip_status"){
  if(typeof body.orderId!=="string")return json({error:"Invalid order"},400);
  const {data:o,error}=await db.from("vip_orders").select("id,status,player_id").eq("id",body.orderId).eq("player_id",player.id).maybeSingle();
  if(error||!o)return json({error:"VIP order not found"},404);
  const {data:p}=await db.from("players").select("vip_expires_at").eq("id",player.id).single();
  return json({ok:true,status:o.status,vipExpiresAt:p?.vip_expires_at??null});
 }
 return json({error:"Unknown VIP payment action"},400);
});