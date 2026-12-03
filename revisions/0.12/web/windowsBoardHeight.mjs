// Native Windows only. The board's true top accounts for variable header height,
// banners, notices, zoom and window resizing, with no brittle ancestor selectors.
export function windowsBoardHeight(viewportHeight,top){
 if(!Number.isFinite(viewportHeight)||!Number.isFinite(top))return 480;
 return Math.max(240,Math.floor(viewportHeight-Math.max(0,top)-20));
}
export function observeWindowsBoardHeight(board){
 let frame=0,stopped=false;
 function measure(){
  if(stopped||!board.isConnected||!board.getClientRects().length)return;
  const height=windowsBoardHeight(window.innerHeight,board.getBoundingClientRect().top)+'px';
  if(board.style.getPropertyValue('--windows-board-height')!==height)board.style.setProperty('--windows-board-height',height);
 }
 function schedule(){if(stopped||frame)return;frame=requestAnimationFrame(()=>{frame=0;measure()})}
 measure();
 window.addEventListener('resize',schedule);
 const observer=typeof ResizeObserver==='function'?new ResizeObserver(schedule):null;
 // Watch ancestors and preceding elements; never change order data or timers.
 for(let node=board;observer&&node&&node!==document.body;node=node.parentElement){
  if(node!==board)observer.observe(node);
  for(let sibling=node.previousElementSibling;sibling;sibling=sibling.previousElementSibling)observer.observe(sibling);
 }
 return ()=>{stopped=true;window.removeEventListener('resize',schedule);observer?.disconnect();if(frame)cancelAnimationFrame(frame)};
}
