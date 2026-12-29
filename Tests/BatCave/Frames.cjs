const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const swift=fs.readFileSync('Yomi/Features/Reader/ChapterReaderView.swift','utf8');
const script=swift.split('let framesScript = #"""')[1].split('"""#')[0].trimEnd().split('\n').slice(1).map(line=>line.slice(4)).join('\n')+'\n';
if (process.argv[2]) assert.equal(script,fs.readFileSync(process.argv[2],'utf8'));
function run({origin='https://batcave.biz',pathname='/reader/4610/23626',subframe=false,pickers=[],buttons=[]}) {
  let window={};
  const document={readyState:"complete",querySelectorAll:q=>q==='select'?pickers:buttons};
  vm.runInNewContext(script,{window,top:subframe?{}:window,document,Event,location:{origin,pathname},setInterval:()=>0});
}
let clicks=0;
const button={textContent:'Frames',getAttribute:key=>key==='aria-pressed'?'false':null,
 closest:()=>null,classList:{contains:()=>false},querySelector:()=>null,click:()=>clicks++};
run({buttons:[button]});
assert.equal(clicks,1);
run({buttons:[button],origin:'https://example.org'});
run({buttons:[button],subframe:true});
run({buttons:[button],pathname:'/settings'});
run({buttons:[{...button,getAttribute:()=> 'true'}]});
run({buttons:[{...button,textContent:'Comments'}]});
assert.equal(clicks,1);
const picker={options:[{...button,index:2,selected:false}],dispatchEvent(e){if(e.type==='change')clicks++}};
run({pickers:[picker]});
assert.equal(picker.selectedIndex,2);
assert.equal(clicks,2);
console.log('Frames controls, current mode, domain and subframe checks passed');
