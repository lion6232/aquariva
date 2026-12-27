import { createClient } from "npm:@supabase/supabase-js@2";
const cors={ "Access-Control-Allow-Origin":"*", "Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods":"POST, OPTIONS" };
function reply(body:unknown,status=200){return new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json; charset=utf-8"}})}
function hex(b:Uint8Array){return [...b].map(x=>x.toString(16).padStart(2,"0")).join("")}
async function hmac(keyBytes:Uint8Array,data:string){const key=await crypto.subtle.importKey("raw",keyBytes,{name:"HMAC",hash:"SHA-256"},false,["sign"]);return new Uint8Array(await crypto.subtle.sign("HMAC",key,new TextEncoder().encode(data)))}
async function verify(initData:string,token:string):Promise<Record<string,string>|null>{
 if(!initData||initData.length>8192)return null;
 const p=new URLSearchParams(initData),hash=p.get("hash")??"";
 if(!/^[a-f0-9]{64}$/i.test(hash))return null;
 const authDate=Number(p.get("auth_date")),now=Math.floor(Date.now()/1000);
 if(!Number.isInteger(authDate)||authDate>now+60||now-authDate>86400)return null;
 const check=[...p.entries()].filter(([k])=>k!=="hash").sort(([a],[b])=>a<b?-1:a>b?1:0).map(([k,v])=>k+"="+v).join("\n");
 const secret=await hmac(new TextEncoder().encode(token),"WebAppData"),calc=hex(await hmac(secret,check));
 const a=new TextEncoder().encode(calc),b=new TextEncoder().encode(hash.toLowerCase());if(a.length!==b.length)return null;
 let mismatch=0;for(let i=0;i<a.length;i++)mismatch|=a[i]^b[i];return mismatch===0?Object.fromEntries(p.entries()):null;
}
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 const url=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),token=Deno.env.get("TELEGRAM_BOT_TOKEN");
 if(!url||!key||!token)return reply({error:"Server configuration is incomplete"},500);
 let body:{initData?:string;action?:"overview"};try{body=await req.json()}catch{return reply({error:"Invalid JSON"},400)}
 const verified=await verify(body.initData??"",token);if(!verified)return reply({error:"Telegram authorization data is invalid or expired"},401);
 let user:{id?:number};try{user=JSON.parse(verified.user??"null")}catch{return reply({error:"Invalid Telegram user"},401)}
 if(!user||!Number.isSafeInteger(user.id)||!user.id)return reply({error:"Telegram user ID is missing"},401);
 const db=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false}});
 const {data:player,error:pe}=await db.from("players").select("id,referral_code").eq("telegram_id",String(user.id)).maybeSingle();
 if(pe||!player)return reply({error:"Player profile not found"},404);
 const start=String(verified.start_param||"");
 let referralLinked=false;
 if(start.startsWith("ref_")){
   const code=start.slice(4).toUpperCase().replace(/[^A-Z0-9]/g,"").slice(0,20);
   if(code&&code!==player.referral_code){
     const {data:referrer}=await db.from("players").select("id").eq("referral_code",code).maybeSingle();
     if(referrer){const {data,error}=await db.rpc("award_aquariva_referral",{p_referrer_id:referrer.id,p_referred_id:player.id});if(error){console.error("Referral award failed",error.message)}else referralLinked=data===true;}
   }
 }
 const [{data:rows,error:le},{count:referralCount,error:re},{data:progress,error:pr}]=await Promise.all([
   db.from("player_progress").select("player_id,current_level,best_level,players!inner(username,display_name)").order("best_level",{ascending:false}).order("current_level",{ascending:false}).limit(50),
   db.from("players").select("id",{count:"exact",head:true}).eq("referred_by",player.id),
   db.from("player_progress").select("current_level,best_level,aqua_coins").eq("player_id",player.id).single()
 ]);
 if(le||re||pr||!progress)return reply({error:"Unable to load social data"},500);
 const leaderboard=(rows??[]).map((r:any,index:number)=>({rank:index+1,player_id:r.player_id,name:r.players?.username?"@"+r.players.username:(r.players?.display_name||"Player"),level:Number(r.best_level||r.current_level||1)}));
 const ownRank=leaderboard.find(x=>x.player_id===player.id)?.rank??null;
 return reply({ok:true,leaderboard,ownRank,referralCode:player.referral_code,referralCount:referralCount??0,referralCoins:(referralCount??0)*100,referralLink:"https://t.me/AquaRivaBot?startapp=ref_"+player.referral_code,referralLinked,progress});
});