// Test the bundled page, including filtering and compatibility with IETF ChaCha20-Poly1305.
const {readFileSync}=require('node:fs'), vm=require('node:vm'), crypto=require('node:crypto'), assert=require('node:assert/strict');
const key=crypto.randomBytes(32), source='7422099479605463706';
const chapterPath="keiyoushi://"+Buffer.from(JSON.stringify({s:source,u:"/story/1",n:"Issue 1"})).toString("base64url");
const backup={version:3, mangas:[{id:'a',sourceId:'keiyoushi_'+source,path:'/story',title:'Test',inLibrary:true,libraryAddedAt:1720000000.25,notes:'secret'},
 {id:'b',sourceId:'keiyoushi_2385956107618754468',path:'/series',title:'Sample',inLibrary:true},
 {id:'d',sourceId:'keiyoushi_'+source,path:'/other',title:'secret',inLibrary:false},
 {id:'c',sourceId:'other',path:'/story',title:'secret',inLibrary:true}],
 chapters:[{mangaId:'a',path:chapterPath,name:'Issue 1',isRead:false,lastPageRead:5},{mangaId:'a',path:"keiyoushi://"+Buffer.from(JSON.stringify({s:source,u:"/story/2",n:"Issue 2"})).toString("base64url"),name:'Issue 2',isRead:false,isBookmarked:true,progress:0},{mangaId:'c',name:'secret' ,isRead:true}],
 categories:[{name:'Drama',id:'1'},{name:'secret',id:'2'}],mangaCategories:[{mangaId:'a',categoryId:'1',extra:'secret'}],novels:['secret']};
let plain, sealed;
const elements={input:{files:[{size:4096,text:async()=>JSON.stringify(backup)}]},button:{},p:{}};
const sandbox={document:{querySelector:n=>elements[n]},crypto:crypto.webcrypto,Uint8Array,Uint32Array,TextEncoder,TextDecoder,location:{pathname:'/library',hash:'#'+key.toString('hex')},history:{replaceState(){}},
 fetch:async (path,opts)=>{
 assert.equal(path,'/library'); const body=Buffer.from(opts.body);
 sealed=body; const decrypt=crypto.createDecipheriv('chacha20-poly1305',key,body.subarray(0,12),{authTagLength:16});
 decrypt.setAuthTag(body.subarray(-16));plain=Buffer.concat([decrypt.update(body.subarray(12,-16)),decrypt.final()]).toString();
 return {ok:true};
 }};
vm.runInNewContext(readFileSync(__dirname+'/../../PanelPunkTV/Resources/transfer.txt','utf8'),sandbox);
(async()=>{
 await elements.button.onclick();
 assert(plain,elements.p.textContent);assert(!plain.includes('secret'));
 const parsed=JSON.parse(plain);
 assert.equal(parsed.mangas.length,2);assert.equal(parsed.chapters.length,2);
 assert.equal(parsed.mangas[0].libraryAddedAt,1720000000.25);
 assert(!('libraryAddedAt' in parsed.mangas[1]));
 assert.equal(parsed.skipped,1);assert.equal(parsed.categories.length,1);
 assert.equal(parsed.chapters[0].lastPageRead,5);
 assert.equal(parsed.chapters[1].isBookmarked,true);
 console.log(JSON.stringify({key:key.toString('base64'),sealed:sealed.toString('base64')}));
})().catch(e=>{console.error(e);process.exitCode=1});
