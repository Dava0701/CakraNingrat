import{supabase}from'./supabaseClient.js';import{shell,toast}from'./ui.js';shell();
async function redirectForRole(){const{data:{user}}=await supabase.auth.getUser();if(!user)return;const{data}=await supabase.from('users').select('role').eq('id',user.id).single();location.href=data?.role==='admin'?'admin/index.html':'katalog.html'}
const login=document.querySelector('#login-form');const reg=document.querySelector('#register-form');
login?.addEventListener('submit',async e=>{e.preventDefault();const f=new FormData(login);const{error}=await supabase.auth.signInWithPassword({email:f.get('email'),password:f.get('password')});if(error)return toast(error.message,'error');redirectForRole()});
reg?.addEventListener('submit',async e=>{e.preventDefault();const f=new FormData(reg);const{data,error}=await supabase.auth.signUp({email:f.get('email'),password:f.get('password'),options:{data:{name:f.get('name')}}});if(error)return toast(error.message,'error');if(data.session)redirectForRole();else toast('Registrasi berhasil. Periksa email Anda untuk konfirmasi.')});
if(!login&&!reg)redirectForRole();
