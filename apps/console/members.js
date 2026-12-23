'use strict';
async function change(action,email) {
  const status = document.querySelector('[role=status]');
  if (!confirm(email+' の'+({invite:'招待',resend:'再招待',enable:'有効化',disable:'利用停止'})[action]+'を実行しますか？')) return;
  const buttons=document.querySelectorAll('button');
  buttons.forEach(b=>b.disabled=true);
  try {
    const result=await fetch('/users',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({action,email})});
    if(!result.ok) throw new Error((await result.json()).error);
    location.reload();
  } catch(e) {
    status.textContent=e.message;
    buttons.forEach(b=>b.disabled=false);
  }
}
document.querySelector('form').onsubmit=e=>{e.preventDefault();change('invite',document.querySelector('input').value);};
document.querySelectorAll('[data-action]').forEach(b=>b.onclick=()=>change(b.dataset.action,b.closest('tr').cells[0].textContent));
