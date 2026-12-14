/* ==========================================================================
   JORNADA DA PACIENTE — regras da trilha (panorama) e dos avisos automáticos.
   Usado por pacientes.html e pela home da plataforma (plataforma.html).
   Só cálculo, sem tela: window.JORNADA.{TRILHA_PADRAO, etapaDe, calcTrilha, avisos}
   ========================================================================== */
(function(){
const _dl=(d)=>{const x=new Date(d);x.setMinutes(x.getMinutes()-x.getTimezoneOffset());return x.toISOString().slice(0,10);};
const hojeStr=()=>_dl(new Date());
const addD=(iso,n)=>{ const [y,m,d]=iso.split("-").map(Number); return _dl(new Date(y,m-1,d+n)); };
const fmtD=(iso)=> iso ? iso.slice(8,10)+"/"+iso.slice(5,7)+"/"+iso.slice(0,4) : "—";
const dd=(iso)=>fmtD(iso).slice(0,5);
const diasEntre=(a,b)=>Math.round((new Date(b)-new Date(a))/864e5);
// passos do pós-consulta (Forms) → nome
const PASSO_H={etapa1:"1ª etapa do tratamento",etapa2:"2ª etapa do tratamento",etapa3:"3ª etapa do tratamento",consulta:"Consulta",retorno:"Retorno",usg:"USG",
  reforco_crossmatch:"Reforço de Crossmatch",reforco_intralipid:"Reforço de Intralipid",vacina:"Vacina",exames_pre:"Exames pré-tratamento",outro:"Outro"};
/* ===== TRILHA (panorama da jornada) =====
   Etapas do percurso da clínica (editáveis pela gestora, tabela clinica_trilha_etapas).
   A situação de cada paciente em cada etapa vem, nesta ordem de prioridade:
   1) o que a equipe marcou à mão (clinica_trilha); 2) feito: procedimento registrado ou
   agenda "realizado"; 3) agendado: horário futuro na Agenda; 4) aguardando: próximo passo
   do pós-consulta. O próximo passo de cada paciente e o atraso saem daí. */
const TRILHA_PADRAO=[
  ["Primeira consulta",null,"primeira consulta,consulta inicial,1ª consulta,consulta"],["Exames pré-tratamento",15,"exames pré,exames pre,exames_pre,coleta de exames,coleta"],
  ["Retorno com exames",30,"retorno"],["Crossmatch",15,"crossmatch"],["1ª etapa do tratamento",15,"1ª etapa,etapa1,primeira etapa"],
  ["2ª etapa do tratamento",30,"2ª etapa,etapa2,segunda etapa"],["3ª etapa do tratamento",30,"3ª etapa,etapa3,terceira etapa"],
  ["Reforço de Crossmatch",30,"reforço de crossmatch,reforco_crossmatch"],["Reforço de Intralipid",30,"intralipid,reforco_intralipid"],
  ["Vacina",30,"vacina"],["USG / gestação",30,"usg,beta,gestação,gestacao"],
].map(([nome,prazo_dias,sinonimos],i)=>({id:"d"+(i+1),nome,ordem:i+1,prazo_dias,sinonimos,ativo:true}));
const norm=(s)=>String(s||"").normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLowerCase().replace(/\s+/g," ").trim();
const chavesEtapa=(e)=>[e.nome,...String(e.sinonimos||"").split(",")].map(norm).filter(Boolean);
// a etapa da trilha que um texto (tipo da agenda, procedimento, passo do Forms) representa — a palavra-chave mais específica vence
function etapaDe(txt, etapas){ const t=norm(txt); if(!t) return null; let best=null, bl=0;
  for(const e of etapas) for(const k of chavesEtapa(e)) if((t===k || t.includes(k)) && k.length>bl){ best=e; bl=k.length; }
  return best; }
const mesmaPac=(x,p)=> x.paciente_id===p.id || (!x.paciente_id && x.paciente && norm(x.paciente)===norm(p.nome));
function calcTrilha(p, cx){
  const h=hojeStr(), ets=cx.etapas, cel={};
  const feitos={}, agds={}, pend={}, man={}; let agGen=null; // horário futuro na Agenda com tipo genérico ("Procedimento"…)
  (cx.real||[]).filter(x=>x.paciente_id===p.id).forEach(x=>{ const e=etapaDe(x.procedimento,ets); if(e && x.data<=h && (!feitos[e.id]||x.data>feitos[e.id].data)) feitos[e.id]={data:x.data,origem:"Procedimento registrado no histórico"}; });
  (cx.ags||[]).filter(a=>mesmaPac(a,p)).forEach(a=>{ const e=etapaDe(a.tipo,ets);
    if(!e){ if(a.status!=="cancelado" && a.status!=="faltou" && a.status!=="realizado" && a.data>=h && (!agGen||a.data<agGen.data)) agGen=a; return; }
    if(a.status==="realizado"){ if(!feitos[e.id]||a.data>feitos[e.id].data) feitos[e.id]={data:a.data,origem:"Agenda: atendimento realizado"}; }
    else if(a.status!=="cancelado" && a.status!=="faltou" && a.data>=h && (!agds[e.id]||a.data<agds[e.id].data)) agds[e.id]={data:a.data,hora:a.hora,origem:"Agenda: "+(a.hora?a.hora.slice(0,5)+" ":"")+(a.profissional||"")}; });
  (cx.acomp||[]).filter(x=>x.situacao!=="concluido" && mesmaPac(x,p)).forEach(x=>{
    (Array.isArray(x.proximos_passos)?x.proximos_passos:[]).forEach(k=>{ const e=etapaDe(k==="outro"?x.proximo_passo_outro:(PASSO_H[k]||k),ets);
      if(e && !pend[e.id]) pend[e.id]={data:x.prazo||null,origem:"Pós-consulta"+(x.responsavel?" · responsável "+x.responsavel:"")}; }); });
  (cx.trilha||[]).filter(r=>r.paciente_id===p.id).forEach(r=>{ man[r.etapa_id]=r; });
  ets.forEach(e=>{ const m=man[e.id];
    if(m) cel[e.id]={st:m.status,data:m.data,obs:m.obs,origem:"Marcado pela equipe",manual:true};
    else if(feitos[e.id]) cel[e.id]={st:"feito",...feitos[e.id]};
    else if(agds[e.id]) cel[e.id]={st:"agendado",...agds[e.id]};
    else if(pend[e.id]) cel[e.id]={st:"pendente",...pend[e.id]};
  });
  // onde ela está: a última etapa feita (pela ordem) e a data do último passo feito
  let ultIdx=-1, ultData=null;
  ets.forEach((e,i)=>{ const c=cel[e.id]; if(c && c.st==="feito"){ ultIdx=i; if(c.data && (!ultData||c.data>ultData)) ultData=c.data; } });
  // próximo passo: o que já está agendado/aguardando (o mais próximo); se nada, a etapa seguinte à última feita
  let prox=null;
  ets.forEach(e=>{ const c=cel[e.id]; if(c && (c.st==="agendado"||c.st==="pendente")){ if(!prox || (c.data||"9999")<(prox.c.data||"9999")) prox={e,c}; } });
  if(!prox){ const e=ets.slice(ultIdx+1).find(e=>!cel[e.id]);
    if(e && agGen){ cel[e.id]={st:"agendado",data:agGen.data,hora:agGen.hora,origem:`Agenda: ${agGen.tipo||"horário"} ${(agGen.hora||"").slice(0,5)} — confira se é esta etapa`}; prox={e,c:cel[e.id]}; }
    else if(e){ const due = ultData && e.prazo_dias ? addD(ultData,Number(e.prazo_dias)) : null; cel[e.id]={st:"a_agendar",data:due,origem:due?`Previsto: ${e.prazo_dias} dias depois do último passo (${fmtD(ultData)})`:"Ninguém agendou esta etapa ainda"}; prox={e,c:cel[e.id]}; } }
  if(prox){ prox.c.prox=true; if((prox.c.st==="pendente"||prox.c.st==="a_agendar") && prox.c.data && prox.c.data<h){ prox.c.atrasado=true; } }
  const st = !prox ? "fim" : prox.c.atrasado ? "atrasado" : prox.c.st;
  const nFeito=ets.filter(e=>cel[e.id] && cel[e.id].st==="feito").length;
  return { cel, prox, st, ultData, nFeito, due: prox ? prox.c.data : null };
}

/* ===== AVISOS AUTOMÁTICOS (para a coordenação) =====
   Lê a jornada de cada paciente e explica o que está acontecendo e o que fazer.
   Tipos (do mais grave ao mais leve):
     atrasado    etapa passou do prazo e nada foi agendado
     faltou      faltou e não remarcou
     pos_vencido próximo passo do pós-consulta com prazo vencido (que não é etapa da trilha)
     pendencia   pendência (exame, resultado, retorno…) vencida
     sem_baixa   horário que já passou e ficou "agendado" na Agenda (foi ou faltou?)
     agendar     próximo passo vence em até 7 dias e não está agendado
     sem_pos     consulta realizada há 2+ dias sem acompanhamento pós-consulta registrado
     parada      sem nenhum movimento há 60+ dias
     inicio      cadastrada sem nada feito nem agendado
     cadastro    falta telefone ou consentimento (LGPD)
   Cada aviso tem uma chave: tratado/adiado pela equipe, só volta se a situação mudar
   ou quando chega a data combinada (ex.: "não atendeu — ligar amanhã"). */
const ehConsulta=(t)=> /consulta|retorno|avalia/i.test(t||"Consulta");
function avisos(pacs, cx, tratados){
  const h=hojeStr(), em7=addD(h,7), out=[];
  const oculto={}; (tratados||[]).forEach(d=>{ if(!d.ate || d.ate>h) oculto[d.paciente_id+"|"+d.chave]=true; });
  pacs.forEach(p=>{
    if(p.etapa==="gestante") return;
    const t=calcTrilha(p,cx); const L=[];
    const add=(o)=>L.push(o);
    const meusAgs=(cx.ags||[]).filter(a=>mesmaPac(a,p));
    const ativo=(a)=>!["cancelado","faltou","realizado"].includes(a.status);
    const futuro=meusAgs.filter(a=>a.data>=h && ativo(a)).sort((a,b)=>a.data.localeCompare(b.data))[0];
    const passados=meusAgs.filter(a=>a.data<h && a.status!=="cancelado").sort((a,b)=>b.data.localeCompare(a.data));
    const ultReal=passados.find(a=>a.status==="realizado");
    const ultMov=[t.ultData, ultReal&&ultReal.data].filter(Boolean).sort().pop()||null;
    const ultAnt = t.ultData ? ets_nome(cx.etapas, t) : null;
    // 1) agenda sem baixa: o horário passou e continua "agendado/confirmado"
    passados.filter(ativo).forEach(a=> add({tipo:"sem_baixa",sev:"bad",chave:"sem_baixa|"+(a.id||a.data),ref:a.data,
      titulo:`${a.tipo||"Atendimento"} de ${dd(a.data)} sem baixa na Agenda`,
      porque:`O horário já passou e continua como "${a.status||"agendado"}". Ela foi atendida ou faltou? Sem essa baixa a trilha não anda.`,acao:"agenda"}));
    // 2) faltou e não remarcou
    const ult=passados.filter(a=>!ativo(a)||a.status==="faltou")[0];
    if(ult && ult.status==="faltou" && !futuro)
      add({tipo:"faltou",sev:"bad",chave:"faltou|"+ult.data,ref:ult.data,titulo:`Faltou em ${dd(ult.data)} e não remarcou`,
        porque:`${ult.tipo||"Atendimento"}${ult.profissional?" com "+ult.profissional:""} ficou como "faltou" e não há outro horário marcado.`,acao:"contato"});
    // 3) próximo passo da trilha
    // horário sem baixa depois do último passo: a pendência real é dar baixa, não "etapa atrasada"
    const semBaixaRecente=passados.some(a=>ativo(a) && (!t.ultData || a.data>=t.ultData));
    if(t.prox){ const {e,c}=t.prox;
      if(c.atrasado && !semBaixaRecente){ const de=c.origem&&c.origem.startsWith("Pós-consulta") ? `O pós-consulta pediu "${e.nome}" com prazo ${dd(c.data)}${c.origem.includes("responsável")?" ("+c.origem.split("· ")[1]+")":""}`
          : ultAnt ? `Último passo: ${ultAnt} em ${dd(t.ultData)}. "${e.nome}" deveria acontecer em até ${e.prazo_dias} dias (até ${dd(c.data)})` : `"${e.nome}" tinha prazo ${dd(c.data)}`;
        add({tipo:"atrasado",sev:"bad",chave:"atrasado|"+e.id+"|"+c.data,ref:c.data,etapa:e,due:c.data,titulo:`${e.nome} atrasada há ${diasEntre(c.data,h)} dia(s)`,
          porque:`${de} e nada foi agendado.`,acao:"contato"}); }
      else if(c.st==="a_agendar" && !c.atrasado && c.data && c.data<=em7)
        add({tipo:"agendar",sev:"warn",chave:"agendar|"+e.id+"|"+c.data,ref:c.data,etapa:e,due:c.data,titulo:`Agendar ${e.nome} até ${dd(c.data)}`,
          porque:`${ultAnt?`Fez ${ultAnt} em ${dd(t.ultData)}; `:""}o prazo desta etapa vence ${c.data===h?"hoje":"em "+diasEntre(h,c.data)+" dia(s)"} e ainda não há horário.`,acao:"contato"});
      else if(c.st==="a_agendar" && !c.data && t.nFeito===0 && !futuro)
        add({tipo:"inicio",sev:"warn",chave:"inicio|"+e.id,etapa:e,titulo:`Ainda sem ${e.nome} marcada`,
          porque:`Está cadastrada${p.criado_em?" desde "+dd(String(p.criado_em).slice(0,10)):""}, mas não tem nada feito nem agendado.`,acao:"contato"});
    }
    // 4) pós-consulta vencido que não virou etapa da trilha (ex.: "Outro")
    (cx.acompTodos||cx.acomp||[]).filter(x=>x.situacao!=="concluido" && mesmaPac(x,p) && x.prazo && x.prazo<h).forEach(x=>{
      const passos=(Array.isArray(x.proximos_passos)?x.proximos_passos:[]).map(k=>k==="outro"?(x.proximo_passo_outro||"Outro"):(PASSO_H[k]||k));
      if(passos.length && passos.every(n=>{ const e=etapaDe(n,cx.etapas); return e && t.cel[e.id]; })) return; // já aparece na trilha
      add({tipo:"pos_vencido",sev:"bad",chave:"pos|"+(x.id||x.prazo),ref:x.prazo,titulo:`Pós-consulta vencido: ${passos.join(" + ")||"próximo passo"}`,
        porque:`Prazo ${dd(x.prazo)}${x.responsavel?" · responsável "+x.responsavel:""}. Continua "${x.situacao==="em_andamento"?"em andamento":"pendente"}" no Acompanhamento.`,acao:"contato"}); });
    // 5) pendências vencidas (exame, resultado, retorno…)
    (cx.pends||[]).filter(x=>x.paciente_id===p.id && x.status==="aberta" && x.vencimento && x.vencimento<h && !String(x.descricao||"").startsWith("Pós-consulta: ")).forEach(x=>
      add({tipo:"pendencia",sev:"bad",chave:"pend|"+x.id,ref:x.vencimento,pend:x,titulo:`Pendência vencida: ${PEND_NOME[x.tipo]||x.tipo}${x.descricao?" · "+x.descricao:""}`,
        porque:`Venceu em ${dd(x.vencimento)} (há ${diasEntre(x.vencimento,h)} dia(s)) e continua aberta.`,acao:"pendencia"}));
    // 6) consulta realizada sem pós-consulta registrado
    const ultCons=passados.find(a=>a.status==="realizado" && ehConsulta(a.tipo));
    if(ultCons && diasEntre(ultCons.data,h)>=2 && diasEntre(ultCons.data,h)<=45 &&
       !(cx.acompTodos||cx.acomp||[]).some(x=>mesmaPac(x,p) && (x.data_consulta||String(x.criado_em||"").slice(0,10))>=ultCons.data))
      add({tipo:"sem_pos",sev:"warn",chave:"sem_pos|"+ultCons.data,ref:ultCons.data,titulo:`Consulta de ${dd(ultCons.data)} sem pós-consulta`,
        porque:`${ultCons.tipo||"Consulta"}${ultCons.profissional?" com "+ultCons.profissional:""} foi realizada, mas ninguém registrou o próximo passo no Acompanhamento.`,acao:"acompanhamento"});
    // 7) parada
    if(!L.some(x=>x.sev==="bad") && !futuro && ultMov && diasEntre(ultMov,h)>=60 && t.st!=="fim")
      add({tipo:"parada",sev:"warn",chave:"parada|"+ultMov,ref:ultMov,titulo:`Sem movimento há ${diasEntre(ultMov,h)} dias`,
        porque:`O último passo foi em ${dd(ultMov)} e não há nada agendado. Vale ligar para saber como ela está.`,acao:"contato"});
    // 8) cadastro incompleto
    const falta=[!p.telefone&&"telefone", !p.consentimento_em&&"consentimento LGPD"].filter(Boolean);
    if(falta.length) add({tipo:"cadastro",sev:"info",chave:"cadastro|"+falta.join(","),titulo:`Cadastro sem ${falta.join(" e ")}`,
      porque:!p.telefone?"Sem telefone a equipe não consegue fazer o contato dos próximos passos.":"Registre a autorização da paciente para o uso dos dados (LGPD).",acao:"cadastro"});
    L.forEach(a=>{ const id=p.id+"|"+a.chave; if(!oculto[id]) out.push({...a,p,t,id}); });
  });
  const R={bad:0,warn:1,info:2}; return out.sort((a,b)=>(R[a.sev]-R[b.sev]) || String(a.ref||"9999").localeCompare(String(b.ref||"9999")));
}
const PEND_NOME={ exame_solicitado:"Exame solicitado", resultado_avaliar:"Resultado a avaliar", retorno:"Retorno", consentimento:"Consentimento", pagamento:"Pagamento", outro:"Outro" };
function ets_nome(etapas,t){ let nm=null; etapas.forEach(e=>{ const c=t.cel[e.id]; if(c&&c.st==="feito"&&c.data===t.ultData) nm=e.nome; }); return nm; }
// contatos já feitos sobre um aviso (tentativas), do mais recente ao mais antigo
function contatosDe(a, tratados){ return (tratados||[]).filter(x=>x.paciente_id===a.p.id && x.chave===a.chave).sort((x,y)=>String(y.criado_em||"").localeCompare(String(x.criado_em||""))); }
window.JORNADA={ TRILHA_PADRAO, PASSO_H, norm, etapaDe, mesmaPac, calcTrilha, avisos, contatosDe, hojeStr, addD };
})();
