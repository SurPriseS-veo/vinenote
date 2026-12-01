import test from 'node:test';
import assert from 'node:assert/strict';
import {ApiError,validateItems,validatePending,validateStats} from '../src/validation.js';
import {planItem,planPendingReconcile} from '../src/import-plan.js';
import {createApiServer,RateLimiter} from '../src/http.js';

const token='vnt_'+'a'.repeat(64);
const now='2026-09-24T12:00:00.000Z';
const later='2026-09-24T12:00:01.000Z';
const order={asin:'B012345678',title:'Article',imageUrl:'https://m.media-amazon.com/images/I/photo.jpg',orderDate:'2026-09-20T12:00:00Z',price:'19,00 €'};
// Doubles : seul le routeur HTTP est testé ici (la vraie base l'est dans store, accounts et api.test.js).
const verifyToken=(provided,scope)=>{
  assert.equal(scope,'import');
  if (provided !== token) throw new ApiError(401,'Jeton d’accès invalide ou révoqué.');
  return {id:1,name:'Extension',scope:'import'};
};
const accounts={verifyToken,resolveSession(){return null;}};
test('validation rejects privileged fields, invalid URLs, unknown ASINs and oversized batches',()=>{
  for (const extra of [{rating:5},{reviewDraft:'private'},{status:'validated'},{imageUrl:'https://attacker.example/photo.jpg'},{asin:'../secret'},{orderDate:'invalid'}]) {
    assert.throws(()=>validateItems({items:[{...order,...extra}]},'orders'));
  }
  assert.throws(()=>validateItems({items:Array(101).fill(order)},'orders'));
  assert.throws(()=>validateItems({items:[{asin:order.asin}]},'reviews'));
  assert.throws(()=>validateStats({stats:{ownerUid:'attacker'}}));
});
test('new order carries only imported fields, with one canonical date; identical rescan writes nothing',()=>{
  const incoming=validateItems({items:[order]},'orders')[0];
  assert.equal(incoming.orderDate,'2026-09-20T12:00:00.000Z');
  const created=planItem(null,incoming,'orders',now);
  assert.deepEqual(created,{asin:order.asin,title:'Article',imageUrl:order.imageUrl,orderDate:'2026-09-20T12:00:00.000Z',price:'19,00 €',status:'ordered',createdAt:now,updatedAt:now});
  assert.deepEqual(planItem(created,incoming,'orders',later),{});
});
test('imports preserve drafts and first validation date; explicit pending can correct status',()=>{
  const current={...planItem(null,validateItems({items:[order]},'orders')[0],'orders',now),reviewDraft:'private',status:'validated',validatedAt:now};
  const incoming={asin:order.asin,isApproved:true};
  assert.deepEqual(planItem(current,incoming,'reviews',later),{});
  assert.deepEqual(planItem(current,{...incoming,isApproved:false},'reviews',later),{status:'reviewed',updatedAt:later});
  assert.throws(()=>planItem(null,incoming,'reviews',now),{status:409});
});
test('pending review list: presence proves delivery, absence only counts after being listed',()=>{
  const listed='Pas encore examiné';
  const items=[
    {asin:'B000000001',status:'ordered'},                            // pas encore livré : jamais touché
    {asin:'B000000002',status:'ordered'},                            // dans la liste : livré
    {asin:'B000000003',status:'testing',reviewStatusText:listed},    // déjà vu, toujours listé
    {asin:'B000000004',status:'received',reviewStatusText:listed},   // vu puis disparu : avis envoyé
    {asin:'B000000005',status:'reviewed'},                           // brouillon de l'app : intact
    {asin:'B000000006',status:'validated',reviewStatusText:listed},  // jamais rétrogradé
  ];
  assert.deepEqual(planPendingReconcile(items,['B000000002','B000000003','B000000005']),[
    {asin:'B000000002',patch:{status:'received',reviewStatusText:listed}},
    {asin:'B000000004',patch:{status:'reviewed',reviewStatusText:'Avis envoyé'}},
  ]);
  assert.deepEqual(planPendingReconcile([{asin:'B000000001',status:'ordered'}],[]),[]);
  assert.deepEqual(validatePending({asins:[]}),[]);
  for (const body of [{asins:['bad']},{asins:['B000000001','B000000001']},{asins:Array(5001).fill('B000000001')},{asins:[],extra:1},{}]) {
    assert.throws(()=>validatePending(body));
  }
});
test('rate limiter rejects excess requests and frees expired buckets',()=>{
  const limiter=new RateLimiter(1,100,2);
  limiter.take('a',0); assert.throws(()=>limiter.take('a',1),{status:429});
  limiter.take('b',1); assert.throws(()=>limiter.take('c',1),{status:429});
  limiter.take('a',101);
});
test('HTTP contract: authorization, narrow responses, validation, errors and CORS',async t=>{
  let fail=false, calls=0;
  const store={
    asins(){return {asins:[order.asin],nextCursor:null};},
    reconcilePending(asins){return {pendingCount:asins.length,receivedCount:0,reviewedCount:0};},
    importItems(){calls++; if(fail) throw new Error('private implementation detail'); return {acceptedCount:1,insertedCount:1,updatedCount:0,unchangedCount:0};},
  };
  const extension='chrome-extension://'+'a'.repeat(32);
  const start=async options=>{
    const server=createApiServer({store,accounts},{logger:{error(){}},...options});
    await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
    t.after(()=>new Promise(resolve=>server.close(resolve)));
    return `http://127.0.0.1:${server.address().port}`;
  };
  const origin=await start({allowedOrigins:[extension]});
  const base=origin+'/v1/import';
  const headers={Authorization:`Bearer ${token}`,'Content-Type':'application/json'};
  assert.equal((await fetch(base+'/asins')).status,401);
  assert.equal((await fetch(base+'/asins',{headers:{Authorization:'Bearer vnt_'+'b'.repeat(64)}})).status,401);
  // Soixante-quatre caractères hexadécimaux sans préfixe ne sont pas un jeton.
  assert.equal((await fetch(base+'/asins',{headers:{Authorization:'Bearer '+'a'.repeat(64)}})).status,401);
  assert.deepEqual(await (await fetch(base+'/asins',{headers})).json(),{asins:[order.asin],nextCursor:null});
  assert.equal((await fetch(base+'/drafts',{headers})).status,404);
  assert.equal((await fetch(origin+'/v1/households/VNTEST/asins',{headers})).status,404);
  assert.equal((await fetch(base+'/orders',{headers})).status,405);
  assert.equal((await fetch(base+'/orders',{method:'POST',headers,body:JSON.stringify({items:[{...order,reviewDraft:'attack'}]})})).status,400);
  assert.equal(calls,0);
  assert.deepEqual(await (await fetch(base+'/pending',{method:'POST',headers,body:JSON.stringify({asins:[order.asin]})})).json(),{pendingCount:1,receivedCount:0,reviewedCount:0});
  assert.equal((await fetch(base+'/pending',{method:'POST',headers,body:JSON.stringify({asins:['../x']})})).status,400);
  assert.equal((await fetch(base+'/orders',{method:'POST',headers,body:JSON.stringify({items:[order]})})).status,200);
  fail=true;
  const response=await fetch(base+'/orders',{method:'POST',headers,body:JSON.stringify({items:[order]})});
  assert.equal(response.status,500); assert.doesNotMatch(await response.text(),/private/);
  // Origines : liste configurée = ces extensions seulement ; la PWA du même hôte passe toujours.
  const from=async (url,value)=>(await fetch(url+'/v1/import/asins',{headers:{...headers,Origin:value}})).status;
  assert.equal(await from(origin,extension),200);
  assert.equal(await from(origin,'chrome-extension://'+'b'.repeat(32)),403);
  assert.equal(await from(origin,'https://evil.example'),403);
  assert.equal(await from(origin,origin),200);
  // Sans liste : toute extension, le jeton restant obligatoire ; jamais un site quelconque.
  const open=await start({});
  assert.equal(await from(open,'chrome-extension://'+'b'.repeat(32)),200);
  assert.equal(await from(open,'https://evil.example'),403);
  assert.equal((await fetch(open+'/v1/import/asins',{headers:{Origin:extension}})).status,401);
  assert.throws(()=>createApiServer({store,accounts},{allowedOrigins:['*']}));
});
test('rate limits: per real client behind the proxy, token quota only after a valid token',async t=>{
  const store={asins(){return {asins:[],nextCursor:null};}};
  const start=async options=>{
    const server=createApiServer({store,accounts},{logger:{error(){}},rateLimit:3,...options});
    await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
    t.after(()=>new Promise(resolve=>server.close(resolve)));
    return `http://127.0.0.1:${server.address().port}/v1/import/asins`;
  };
  const good={Authorization:`Bearer ${token}`}, bad={Authorization:'Bearer vnt_'+'b'.repeat(64)};
  const status=async (url,headers)=>(await fetch(url,{headers})).status;
  // Un client qui épuise son compteur ne bloque pas les autres adresses.
  let url=await start({trustProxy:true});
  for (let i=0;i<3;i++) assert.equal(await status(url,{...bad,'X-Forwarded-For':'203.0.113.9'}),401);
  assert.equal(await status(url,{...bad,'X-Forwarded-For':'203.0.113.9'}),429);
  // Les jetons faux n'ont pas entamé le quota du jeton valide.
  assert.equal(await status(url,{...good,'X-Forwarded-For':'198.51.100.7'}),200);
  // Valeur non IP : repli sur l'adresse du socket, jamais une clé de compteur libre.
  assert.equal(await status(url,{...good,'X-Forwarded-For':'not-an-ip'}),200);
  // Sans proxy déclaré, l'en-tête est ignoré : un client ne choisit pas son compteur.
  url=await start({trustProxy:false});
  for (let i=0;i<3;i++) assert.equal(await status(url,{...bad,'X-Forwarded-For':`203.0.113.${i}`}),401);
  assert.equal(await status(url,{...good,'X-Forwarded-For':'198.51.100.7'}),429);
});
