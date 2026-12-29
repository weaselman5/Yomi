// Exercise the layout logic actually sent to WebKit with synthetic document geometry.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const source = fs.readFileSync('Yomi/Features/Reader/ChapterReaderView.swift', 'utf8');
const script = source.split('let pageLayout = """')[1].split('"""')[0];
const read = new Function('document','innerHeight','innerWidth','resume','scrollY','Event',script);
let scroll=0, picker, blocked=false;
const images=Array.from({length:47},(_,i)=>({
    getBoundingClientRect:()=>({left:0,right:400,width:400,height:700,top:i*700-scroll,bottom:(i+1)*700-scroll}),
    scrollIntoView(){scroll=i*700}, closest:()=>null, tagName:'IMG', naturalWidth:1024,complete:true
}));
const doc={
    visibilityState:'visible',
    querySelector:()=>blocked,
    querySelectorAll:q=>q==='select'?(picker?[picker]:[]):images,
    elementFromPoint:(x,y)=>images[Math.floor((y+scroll)/700)]
};
function sample(resume=0){return read(doc,700,400,resume,scroll,Event)}
assert.equal(sample().index,0);
assert.equal(sample(3).restoring,true);
assert.equal(sample().index,3);
assert.equal(sample().count,47);
scroll+=420;
assert.equal(sample().index,4);
blocked=true; assert.equal(sample(),null); blocked=false;
scroll=0; images.length=1;
assert.equal(sample(),null);
picker={getAttribute:()=>null,name:'pages',options:Array.from({length:47},(_,i)=>({text:'Page '+(i+1)})),selectedIndex:0,dispatchEvent(e){assert.equal(e.type,'change')}};
assert.equal(sample(3).restoring,true);
assert.equal(sample().index,3);
assert.equal(sample().count,47);
images[0].complete=false; assert.equal(sample(),null);
images[0].complete=true; doc.visibilityState='hidden'; assert.equal(sample(),null);
console.log('Passed stacked and single-page resume, visible page selection, hidden, blocked and unloaded page checks.');
const loaded=new Function('document','innerWidth',source.split('let issueLoaded = """')[1].split('"""')[0]);
doc.visibilityState='visible';
doc.title='Read Saga (2012-) #1 comics online for free';
images.length=0;
assert.equal(loaded(doc,400),true);
assert.equal(sample(),null);
blocked=true; assert.equal(loaded(doc,400),false); blocked=false;
doc.title='404 Not Found';assert.equal(loaded(doc,400),false);
doc.title='Just a moment';assert.equal(loaded(doc,400),false);
console.log('Frames without page numbers, verification and error checks passed.');
