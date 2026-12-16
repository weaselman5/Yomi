// Bundle offline with esbuild as described in README. Never send a raw backup.
import { chacha20poly1305 } from '@noble/ciphers/chacha';
import { hexToBytes, concatBytes, utf8ToBytes } from '@noble/ciphers/utils';
const field = document.querySelector('input'), status = document.querySelector('p'), send = document.querySelector('button');
const key = hexToBytes(location.hash.slice(1));
history.replaceState(null,'',location.pathname);
send.onclick = async () => {
  send.disabled = true;
  try {
    const file = field.files[0];
    if (!file) throw Error('Choose a file first.');
    if (file.size > 128*1024*1024) throw Error('File too large (128 MB maximum).');
    let content;
    if (location.pathname === '/cover') {
      if (!['image/jpeg','image/png','image/webp'].includes(file.type)) throw Error('Choose a JPEG, PNG or WebP.');
      content = new Uint8Array(await file.arrayBuffer());
    } else {
      status.textContent = 'Reading your backup locally…';
      const data = JSON.parse(await file.text());
      if (data.version !== 3 || !Array.isArray(data.mangas) || !Array.isArray(data.chapters)) throw Error('Choose a PanelPunk Yomi Backup JSON file.');
      const sources = ['keiyoushi_7422099479605463706','keiyoushi_2385956107618754468'];
      const active = data.chapters.filter(c => c.progress || c.lastPageRead || c.isRead || c.isBookmarked);
      const touched = new Set(active.map(c => c.mangaId));
      const mangas = data.mangas.filter(m => sources.includes(m.sourceId) && (m.inLibrary || touched.has(m.id))).map(({id,sourceId,path,title,inLibrary,libraryAddedAt,coverURL,lastReadAt,readingStatus,author,artist,genres}) => ({id,sourceId,path,title,inLibrary,libraryAddedAt,coverURL,lastReadAt,readingStatus,author,artist,genres}));
      const ids = new Set(mangas.map(m => m.id));
      const chapters = active.filter(c => ids.has(c.mangaId)).map(({mangaId,path,name,chapterNumber,isRead,isBookmarked,progress,lastPageRead,readAt})=>({mangaId,path,name,chapterNumber,isRead,isBookmarked,progress,lastPageRead,readAt}));
      const links = (data.mangaCategories||[]).filter(x=>ids.has(x.mangaId)).map(({mangaId,categoryId}) => ({mangaId,categoryId}));
      const categories = (data.categories||[]).filter(c=>links.some(l=>l.categoryId===c.id)).map(({id,name})=>({id,name}));
      content = utf8ToBytes(JSON.stringify({mangas,chapters,categories,links,skipped:data.mangas.filter(m => !sources.includes(m.sourceId)).length}));
    }
    if (content.length > 16*1024*1024) throw Error('Transfer exceeds 16 MB.');
    const nonce = crypto.getRandomValues(new Uint8Array(12));
    const body = concatBytes(nonce,chacha20poly1305(key,nonce).encrypt(content));
    const res = await fetch(location.pathname,{method:'POST',body,cache:'no-store'});
    if (!res.ok) throw Error('Reopen the import screen and scan the new code.');
    status.textContent='Received. Confirm on Apple TV.';
    field.disabled=true;
  } catch(e) { status.textContent=e.message; send.disabled=false; }
};
