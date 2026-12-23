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
  // o que as atendentes lançaram no Forms do pós-consulta
  const passosE=(x)=>(Array.isArray(x.proximos_passos)?x.proximos_passos:[]).map(k=>etapaDe(k==="outro"?x.proximo_passo_outro:(PASSO_H[k]||k),ets)).filter(Boolean);
  const meusAc=(cx.acompTodos||cx.acomp||[]).filter(x=>mesmaPac(x,p));
  // houve consulta (data_consulta do Forms) = a primeira consulta foi feita
  const cons=meusAc.map(x=>x.data_consulta).filter(d=>d && d<=h).sort()[0];
  if(cons && ets[0] && !feitos[ets[0].id]) feitos[ets[0].id]={data:cons,origem:"Pós-consulta (Forms) de "+fmtD(cons)};
  meusAc.forEach(x=>{
    if(x.situacao==="concluido"){ const d=String(x.concluido_em||x.data_agendada||x.prazo||"").slice(0,10);
      if(d && d<=h) passosE(x).forEach(e=>{ if(!feitos[e.id]) feitos[e.id]={data:d,origem:"Pós-consulta concluído"}; }); return; }
    if(x.data_agendada) passosE(x).forEach(e=>{ if(feitos[e.id]) return;
      if(x.data_agendada>=h){ if(!agds[e.id]||x.data_agendada<agds[e.id].data) agds[e.id]={data:x.data_agendada,origem:"Forms: data agendada"+(x.responsavel?" · "+x.responsavel:"")}; }
      else if(!pend[e.id]) pend[e.id]={data:x.data_agendada,origem:"Forms: estava agendado para "+fmtD(x.data_agendada)+" — confirme se foi feito"}; });
  });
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
  // conduta definida = existe um próximo passo COM data (agendado, ou aguardando/a agendar com prazo)
  const semConduta = !prox || (prox.c.st!=="agendado" && !prox.c.data);
  return { cel, prox, st, ultData, nFeito, due: prox ? prox.c.data : null, semConduta };
}

/* ===== AVISOS AUTOMÁTICOS (para a coordenação) =====
   Lê a jornada de cada paciente e explica o que está acontecendo e o que fazer.
   Tipos (do mais grave ao mais leve):
     atrasado    etapa passou do prazo e nada foi agendado
     faltou      faltou e não remarcou
     pos_vencido próximo passo do pós-consulta com prazo vencido (que não é etapa da trilha)
     pendencia   pendência (exame, resultado, retorno…) vencida
     sem_baixa   horário que já passou e ficou "agendado" na Agenda (foi ou faltou?)
     sem_conduta paciente ativa sem próximo passo com data (não some até a conduta ser definida ou ela ter alta)
     agendar     próximo passo vence em até 7 dias e não está agendado (avisa ANTES de atrasar)
     aguardando  etapa "aguardando" com prazo nos próximos 7 dias — confirmar se andou
     pend_vence  pendência / pós-consulta vencendo nos próximos 7 dias
     planejar    próximo passo vence em 8 a 21 dias — já dá para agendar
     sem_pos     consulta realizada há 2+ dias sem acompanhamento pós-consulta registrado
     parada      sem nenhum movimento há 60+ dias
     cadastro    falta telefone ou consentimento (LGPD)
   Cada aviso tem uma chave: tratado/adiado pela equipe, só volta se a situação mudar
   ou quando chega a data combinada (ex.: "não atendeu — ligar amanhã"). */
const ehConsulta=(t)=> /consulta|retorno|avalia/i.test(t||"Consulta");
function avisos(pacs, cx, tratados){
  const h=hojeStr(), em7=addD(h,7), em21=addD(h,21), out=[];
  const oculto={}; (tratados||[]).forEach(d=>{ if(!d.ate || d.ate>h) oculto[d.paciente_id+"|"+d.chave]=true; });
  const dup=duplicados(pacs);
  pacs.forEach(p=>{
    if(p.etapa==="gestante" || fora(p,cx) || ehAntiga(p,cx,tratados)) return;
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
      else if(c.st==="a_agendar" && !c.atrasado && c.data && c.data<=em21)
        add({tipo:"planejar",sev:"prox",chave:"planejar|"+e.id+"|"+c.data,ref:c.data,etapa:e,due:c.data,titulo:`Já pode agendar ${e.nome} (prazo ${dd(c.data)})`,
          porque:`${ultAnt?`Fez ${ultAnt} em ${dd(t.ultData)}. `:""}Faltam ${diasEntre(h,c.data)} dias para o prazo — agendando agora ela não atrasa.`,acao:"contato"});
      else if(c.st==="pendente" && !c.atrasado && c.data && c.data<=em7)
        add({tipo:"aguardando",sev:"warn",chave:"aguardando|"+e.id+"|"+c.data,ref:c.data,etapa:e,due:c.data,titulo:`${e.nome}: prazo em ${c.data===h?"hoje":diasEntre(h,c.data)+" dia(s)"} (${dd(c.data)})`,
          porque:`Está como "aguardando"${c.obs?` (${c.obs})`:""}. Confirme se andou — resultado, autorização ou decisão da paciente — antes de vencer.`,acao:"contato"});
    }
    // 3b) SEM CONDUTA: toda paciente ativa precisa de um próximo passo com data. Não dá para dispensar:
    //     some quando a conduta é definida (etapa agendada ou com prazo) ou quando ela recebe alta.
    if(t.semConduta && !L.some(x=>x.tipo==="faltou"||x.tipo==="sem_baixa"))
      add({tipo:"sem_conduta",sev:"bad",fixo:true,chave:"conduta|"+(t.prox?t.prox.e.id:"fim"),etapa:t.prox?t.prox.e:null,
        titulo: !t.prox ? "Trilha completa — definir alta ou próxima conduta" : `Sem conduta definida · próximo: ${t.prox.e.nome}`,
        porque: !t.prox ? "Todas as etapas estão feitas ou não se aplicam, mas ela continua ativa na lista. Dê alta ou defina o que vem agora."
          : t.nFeito===0 ? `Está cadastrada${p.criado_em?" desde "+dd(String(p.criado_em).slice(0,10)):""} sem nada feito nem agendado. Defina a data do primeiro passo.`
          : `${ultAnt?`Último passo: ${ultAnt} em ${dd(t.ultData)}. `:""}"${t.prox.e.nome}" não tem data nem prazo — ninguém sabe quando ela volta.`,acao:"conduta"});
    // 4) pós-consulta vencido que não virou etapa da trilha (ex.: "Outro")
    (cx.acompTodos||cx.acomp||[]).filter(x=>x.situacao!=="concluido" && mesmaPac(x,p) && x.prazo && x.prazo<h).forEach(x=>{
      const passos=(Array.isArray(x.proximos_passos)?x.proximos_passos:[]).map(k=>k==="outro"?(x.proximo_passo_outro||"Outro"):(PASSO_H[k]||k));
      if(passos.length && passos.every(n=>{ const e=etapaDe(n,cx.etapas); return e && t.cel[e.id]; })) return; // já aparece na trilha
      add({tipo:"pos_vencido",sev:"bad",chave:"pos|"+(x.id||x.prazo),ref:x.prazo,titulo:`Pós-consulta vencido: ${passos.join(" + ")||"próximo passo"}`,
        porque:`Prazo ${dd(x.prazo)}${x.responsavel?" · responsável "+x.responsavel:""}. Continua "${x.situacao==="em_andamento"?"em andamento":"pendente"}" no Pós-consulta.`,acao:"contato"}); });
    // 5) pendências vencidas (exame, resultado, retorno…)
    (cx.pends||[]).filter(x=>x.paciente_id===p.id && x.status==="aberta" && x.vencimento && x.vencimento<h && !String(x.descricao||"").startsWith("Pós-consulta: ")).forEach(x=>
      add({tipo:"pendencia",sev:"bad",chave:"pend|"+x.id,ref:x.vencimento,pend:x,titulo:`Pendência vencida: ${PEND_NOME[x.tipo]||x.tipo}${x.descricao?" · "+x.descricao:""}`,
        porque:`Venceu em ${dd(x.vencimento)} (há ${diasEntre(x.vencimento,h)} dia(s)) e continua aberta.`,acao:"pendencia"}));
    // 5b) avisar ANTES: pós-consulta e pendências que vencem nos próximos 7 dias
    (cx.acompTodos||cx.acomp||[]).filter(x=>x.situacao!=="concluido" && mesmaPac(x,p) && x.prazo && x.prazo>=h && x.prazo<=em7).forEach(x=>{
      const passos=(Array.isArray(x.proximos_passos)?x.proximos_passos:[]).map(k=>k==="outro"?(x.proximo_passo_outro||"Outro"):(PASSO_H[k]||k));
      if(passos.length && passos.every(n=>{ const e=etapaDe(n,cx.etapas); return e && t.cel[e.id]; })) return;
      add({tipo:"pend_vence",sev:"warn",chave:"posv|"+(x.id||x.prazo),ref:x.prazo,titulo:`Pós-consulta vence ${x.prazo===h?"hoje":"em "+diasEntre(h,x.prazo)+" dia(s)"}: ${passos.join(" + ")||"próximo passo"}`,
        porque:`Prazo ${dd(x.prazo)}${x.responsavel?" · responsável "+x.responsavel:""}.`,acao:"contato"}); });
    (cx.pends||[]).filter(x=>x.paciente_id===p.id && x.status==="aberta" && x.vencimento && x.vencimento>=h && x.vencimento<=em7 && !String(x.descricao||"").startsWith("Pós-consulta: ")).forEach(x=>
      add({tipo:"pend_vence",sev:"warn",chave:"pendv|"+x.id,ref:x.vencimento,pend:x,titulo:`Pendência vence ${x.vencimento===h?"hoje":"em "+diasEntre(h,x.vencimento)+" dia(s)"}: ${PEND_NOME[x.tipo]||x.tipo}${x.descricao?" · "+x.descricao:""}`,
        porque:`Prazo ${dd(x.vencimento)}. Resolva antes de vencer.`,acao:"pendencia"}));
    // 6) consulta realizada sem pós-consulta registrado
    const ultCons=passados.find(a=>a.status==="realizado" && ehConsulta(a.tipo));
    if(ultCons && diasEntre(ultCons.data,h)>=2 && diasEntre(ultCons.data,h)<=45 &&
       !(cx.acompTodos||cx.acomp||[]).some(x=>mesmaPac(x,p) && (x.data_consulta||String(x.criado_em||"").slice(0,10))>=ultCons.data))
      add({tipo:"sem_pos",sev:"warn",chave:"sem_pos|"+ultCons.data,ref:ultCons.data,titulo:`Consulta de ${dd(ultCons.data)} sem pós-consulta`,
        porque:`${ultCons.tipo||"Consulta"}${ultCons.profissional?" com "+ultCons.profissional:""} foi realizada, mas ninguém registrou o próximo passo no pós-consulta.`,acao:"acompanhamento"});
    // 7) parada
    if(!L.some(x=>x.sev==="bad") && !t.semConduta && !futuro && ultMov && diasEntre(ultMov,h)>=60 && t.st!=="fim")
      add({tipo:"parada",sev:"warn",chave:"parada|"+ultMov,ref:ultMov,titulo:`Sem movimento há ${diasEntre(ultMov,h)} dias`,
        porque:`O último passo foi em ${dd(ultMov)} e não há nada agendado. Vale ligar para saber como ela está.`,acao:"contato"});
    // 7b) PREPARO: o que falta para a próxima vinda — avisa com antecedência (15 dias se ela vem de fora, 7 se mora aqui)
    const prep=preparoDe(p,cx), vinda=proximaVinda(p,cx,t), jan=janelaPreparo(p);
    const deFora=p.de_fora?` Ela vem de ${p.cidade||"outra cidade"} — não dá para resolver na hora.`:"";
    if(prep.falta.length){ const itens=prep.falta.map(r=>r.item), lista=itens.join(", ");
      const ch="preparo|"+(vinda?vinda.data:"sem_data")+"|"+prep.falta.map(r=>r.chave).sort().join(",");
      if(vinda){ const n=diasEntre(h,vinda.data);
        if(n<=jan) add({tipo:"preparo",sev:n<=(p.de_fora?7:3)?"bad":"warn",chave:ch,ref:vinda.data,due:vinda.data,itens,
          titulo:`Falta${itens.length>1?"m":""} ${itens.length} ite${itens.length>1?"ns":"m"} para ${vinda.oque} de ${dd(vinda.data)}${n===0?" (hoje)":n===1?" (amanhã)":` (em ${n} dias)`}`,
          porque:`Pendente: ${lista}.${deFora}`,acao:"preparo"});
        else if(n<=jan+14) add({tipo:"preparo",sev:"prox",chave:ch,ref:vinda.data,due:vinda.data,itens,titulo:`Preparo para ${vinda.oque} de ${dd(vinda.data)}: ${itens.length} pendente(s)`,
          porque:`Pendente: ${lista}. Ainda há tempo — resolva antes dos ${jan} dias.${deFora}`,acao:"preparo"}); }
      else add({tipo:"preparo",sev:"info",chave:ch,itens,titulo:`${itens.length} ite${itens.length>1?"ns":"m"} de preparo pendente(s)`,
          porque:`Pendente: ${lista}. Ainda não há data marcada — quando marcar, o aviso passa a contar os dias.`,acao:"preparo"}); }
    // 7c) confirmar presença: vinda em até 2 dias (15 se é de fora: confirmar viagem e preparo) e o horário não está confirmado
    if(vinda && vinda.ag && vinda.ag.status!=="confirmado"){ const n=diasEntre(h,vinda.data);
      if(n<=2 || (p.de_fora && n<=15 && n>=13)) add({tipo:"confirmar",sev:"warn",chave:"confirmar|"+(vinda.ag.id||vinda.data)+"|"+(n<=2?"d2":"d15"),ref:vinda.data,
        titulo:n<=2?`Confirmar presença: ${vinda.oque} ${n===0?"hoje":n===1?"amanhã":"em 2 dias"} (${dd(vinda.data)}${vinda.hora?" "+vinda.hora.slice(0,5):""})`:`Paciente de fora: confirmar a vinda de ${dd(vinda.data)}`,
        porque:(n<=2?"Ligue para confirmar o horário":"Faltam 15 dias: confirme a viagem")+(prep.falta.length?` e cobre o que falta: ${prep.falta.map(r=>r.item).join(", ")}.`:" e se está tudo pronto (exames, termos, pagamento).")+deFora,acao:"contato"}); }
    // 7d) possível cadastro duplicado
    if(dup[p.id]) add({tipo:"duplicado",sev:"info",chave:"dup|"+dup[p.id].map(x=>x.p.id).sort().join(","),dups:dup[p.id],
      titulo:`Possível cadastro duplicado: ${dup[p.id].map(x=>x.p.nome+(x.p.arquivada?" (arquivada)":"")).join(", ")}`,
      porque:`Mesmo ${[...new Set(dup[p.id].map(x=>x.por))].join(" / ")}${dup[p.id].every(x=>p.nascimento && x.p.nascimento===p.nascimento)?" e mesma data de nascimento":" — confira a data de nascimento (só dá para juntar se for igual nos dois)"}. Se for a mesma pessoa, junte os cadastros: agenda, pós-consulta, trilha, preparo e lançamentos ficam num cadastro só.`,acao:"juntar"});
    // 8) cadastro incompleto
    const falta=[!p.telefone&&"telefone", !p.medico_responsavel_id&&"médico responsável", !p.consentimento_em&&"consentimento LGPD"].filter(Boolean);
    if(falta.length) add({tipo:"cadastro",sev:"info",chave:"cadastro|"+falta.join(","),titulo:`Cadastro sem ${falta.join(" e ")}`,
      porque:!p.telefone?"Sem telefone a equipe não consegue fazer o contato dos próximos passos.":!p.medico_responsavel_id?"Sem médico responsável a paciente não aparece no filtro do médico nem na produtividade.":"Registre a autorização da paciente para o uso dos dados (LGPD).",acao:"cadastro"});
    L.forEach(a=>{ const id=p.id+"|"+a.chave; if(a.fixo || !oculto[id]) out.push({...a,p,t,id}); });
  });
  const R={bad:0,warn:1,prox:2,info:3}; return out.sort((a,b)=>(R[a.sev]-R[b.sev]) || String(a.ref||"9999").localeCompare(String(b.ref||"9999")));
}
const PEND_NOME={ exame_solicitado:"Exame solicitado", resultado_avaliar:"Resultado a avaliar", retorno:"Retorno", consentimento:"Consentimento", pagamento:"Pagamento", outro:"Outro" };
function ets_nome(etapas,t){ let nm=null; etapas.forEach(e=>{ const c=t.cel[e.id]; if(c&&c.st==="feito"&&c.data===t.ultData) nm=e.nome; }); return nm; }
// contatos já feitos sobre um aviso (tentativas), do mais recente ao mais antigo
function contatosDe(a, tratados){ return (tratados||[]).filter(x=>x.paciente_id===a.p.id && x.chave===a.chave).sort((x,y)=>String(y.criado_em||"").localeCompare(String(x.criado_em||""))); }
/* ===== PLANO DA SEMANA =====
   O que a coordenação tem para fazer em cada dia de [ini, ini+n): horários da Agenda das pacientes,
   prazos das etapas, pós-consulta e pendências, e os contatos combinados (ligar de novo / retomar).
   O que já venceu antes de hoje vai para o dia "atrasados". */
function semana(pacs, cx, tratados, ini, n){
  const h=hojeStr(); n=n||7; const fim=addD(ini,n-1); const it=[];
  const dia=(d)=> d<h ? (ini<=h ? "atrasado" : null) : (d>=ini && d<=fim ? d : null);
  const byId={}; pacs.forEach(p=>byId[p.id]=p);
  pacs.forEach(p=>{
    if(p.etapa==="gestante" || fora(p,cx) || ehAntiga(p,cx,tratados)) return; const t=calcTrilha(p,cx);
    const prep=preparoDe(p,cx), faltaTx=prep.falta.length?" · ⚠ falta: "+prep.falta.map(r=>r.item).join(", "):"", foraTx=p.de_fora?" · 🚌 de fora":"";
    (cx.ags||[]).filter(a=>mesmaPac(a,p) && a.data>=h && !["cancelado","faltou","realizado"].includes(a.status)).forEach(a=>{
      if(a.data>=ini && a.data<=fim) it.push({dia:a.data,ord:a.hora||"",ic:"📅",cls:prep.falta.length?"bad":"agenda",p,titulo:`${(a.hora||"").slice(0,5)} ${a.tipo||"Atendimento"}`.trim(),sub:`${a.profissional||""}${a.status==="confirmado"?" · confirmado":" · confirmar presença"}${faltaTx}${foraTx}`});
      // ligação de confirmação: D-2 (D-15 também, se ela vem de fora)
      if(a.status!=="confirmado") [2].concat(p.de_fora?[15]:[]).forEach(k=>{ let d=addD(a.data,-k); if(d<h) d=(k===2?h:null); if(!d || d<ini || d>fim) return;
        it.push({dia:d,ord:"0",ic:"☎️",cls:prep.falta.length?"bad":"contato",p,titulo:k===2?`Confirmar presença de ${dd(a.data)} (${a.tipo||"atendimento"})`:`De fora: confirmar a vinda de ${dd(a.data)}`,sub:(prep.falta.length?"cobrar: "+prep.falta.map(r=>r.item).join(", "):"conferir exames, termos e pagamento")+foraTx}); });
    });
    // trilha agendada (pelo Forms) sem horário na Agenda
    if(t.prox && t.prox.c.st==="agendado" && t.prox.c.data>=ini && t.prox.c.data<=fim && String(t.prox.c.origem||"").startsWith("Forms"))
      it.push({dia:t.prox.c.data,ord:"~",ic:"📅",cls:prep.falta.length?"bad":"agenda",p,titulo:`${t.prox.e.nome} (data do Forms)`,sub:"lance o horário na Agenda"+faltaTx+foraTx});
    if(t.prox && t.prox.c.data && t.prox.c.st!=="agendado"){ const d=dia(t.prox.c.data), e=t.prox.e, c=t.prox.c;
      if(d) it.push({dia:d,ord:"~",ic:c.st==="pendente"?"⏳":"＋",cls:d==="atrasado"?"bad":"prazo",p,titulo:c.st==="pendente"?`Prazo: ${e.nome} (aguardando)`:`Prazo para agendar: ${e.nome}`,sub:c.origem||""}); }
    if(t.semConduta) it.push({dia:ini<=h?"atrasado":null,ord:"",ic:"⚠️",cls:"bad",p,titulo:"Sem conduta definida",sub:t.prox?`próximo: ${t.prox.e.nome} — sem data`:"trilha completa — alta ou nova conduta"});
    (cx.acompTodos||cx.acomp||[]).filter(x=>x.situacao!=="concluido" && mesmaPac(x,p) && x.prazo).forEach(x=>{ const d=dia(x.prazo); if(!d) return;
      const passos=(Array.isArray(x.proximos_passos)?x.proximos_passos:[]).map(k=>k==="outro"?(x.proximo_passo_outro||"Outro"):(PASSO_H[k]||k));
      it.push({dia:d,ord:"~",ic:"📋",cls:d==="atrasado"?"bad":"prazo",p,titulo:`Pós-consulta: ${passos.join(" + ")||"próximo passo"}`,sub:x.responsavel?"responsável "+x.responsavel:""}); });
    (cx.pends||[]).filter(x=>x.paciente_id===p.id && x.status==="aberta" && x.vencimento && !String(x.descricao||"").startsWith("Pós-consulta: ")).forEach(x=>{ const d=dia(x.vencimento); if(!d) return;
      it.push({dia:d,ord:"~",ic:"🧪",cls:d==="atrasado"?"bad":"prazo",p,titulo:`Pendência: ${PEND_NOME[x.tipo]||x.tipo}${x.descricao?" · "+x.descricao:""}`,sub:""}); });
  });
  // contatos combinados: o registro mais recente de cada aviso com data para voltar
  const ult={}; (tratados||[]).forEach(x=>{ const k=x.paciente_id+"|"+x.chave; if(!ult[k] || String(x.criado_em||"")>String(ult[k].criado_em||"")) ult[k]=x; });
  Object.values(ult).forEach(x=>{ if(!x.ate || !byId[x.paciente_id]) return; const d=x.ate<=h ? (ini<=h?h:null) : (x.ate<=fim && x.ate>=ini ? x.ate : null); if(!d) return;
    const tx={nao_atendeu:"Ligar de novo (não atendeu)",retorna:"Retomar contato (ficou de dar retorno)",adiado:"Rever aviso",agendou:"Conferir se o horário entrou na Agenda"}[x.acao]||"Retomar";
    it.push({dia:d,ord:"0",ic:"📞",cls:"contato",p:byId[x.paciente_id],titulo:tx,sub:x.obs||""}); });
  const dias=[]; if(ini<=h) dias.push("atrasado"); for(let i=0;i<n;i++) dias.push(addD(ini,i));
  return dias.map(d=>({dia:d, itens:it.filter(x=>x.dia===d).sort((a,b)=>String(a.ord).localeCompare(String(b.ord))||a.p.nome.localeCompare(b.p.nome))}));
}

/* ===== PREPARO (checklist do que falta para o próximo passo) =====
   Lançado pelas atendentes no Forms ("O que ainda falta" / "O que já foi feito") ou marcado na plataforma. */
function preparoDe(p, cx){ const L=(cx.preparo||[]).filter(r=>r.paciente_id===p.id);
  return { falta:L.filter(r=>r.status==="falta"), ok:L.filter(r=>r.status==="ok"), na:L.filter(r=>r.status==="nao_se_aplica"), todos:L }; }
// a próxima vinda dela à clínica: horário na Agenda ou etapa agendada na trilha
function proximaVinda(p, cx, t){ const h=hojeStr();
  const a=(cx.ags||[]).filter(a=>mesmaPac(a,p) && a.data>=h && !["cancelado","faltou","realizado"].includes(a.status)).sort((x,y)=>(x.data+(x.hora||"")).localeCompare(y.data+(y.hora||"")))[0];
  const tr = t && t.prox && t.prox.c.st==="agendado" && t.prox.c.data>=h ? t.prox : null;
  if(a && (!tr || a.data<=tr.c.data)) return {data:a.data,hora:a.hora,oque:a.tipo||"Atendimento",ag:a};
  if(tr) return {data:tr.c.data,hora:tr.c.hora,oque:tr.e.nome};
  return null; }
const janelaPreparo=(p)=> p.de_fora ? 15 : 7;
/* ===== TRIAGEM DAS ANTIGAS =====
   Último movimento da paciente (qualquer coisa: atendimento, agendamento, Forms, trilha, checklist, contato).
   Sem nada há 6+ meses → vai para "Revisar" (arquivar ou manter), fora dos avisos e do panorama. */
const DIAS_ANTIGA=180;
function ultimoMov(p, cx){ const ds=[];
  (cx.real||[]).forEach(x=>{ if(x.paciente_id===p.id) ds.push(x.data); });
  (cx.ags||[]).forEach(a=>{ if(mesmaPac(a,p) && a.status!=="cancelado") ds.push(a.data); });
  (cx.acompTodos||cx.acomp||[]).forEach(x=>{ if(mesmaPac(x,p)) ds.push(x.data_consulta||String(x.criado_em||"").slice(0,10), x.data_agendada); });
  (cx.trilha||[]).forEach(r=>{ if(r.paciente_id===p.id) ds.push(r.data, String(r.atualizado_em||"").slice(0,10)); });
  (cx.preparo||[]).forEach(r=>{ if(r.paciente_id===p.id && r.origem==="Plataforma") ds.push(String(r.atualizado_em||"").slice(0,10)); });
  (cx.tratados||[]).forEach(r=>{ if(r.paciente_id===p.id && r.chave!=="triagem") ds.push(String(r.criado_em||"").slice(0,10)); });
  (cx.notas||[]).forEach(r=>{ if(r.paciente_id===p.id) ds.push(String(r.criado_em||"").slice(0,10)); });
  const v=ds.filter(Boolean).sort().pop()||null;
  return v || (p.criado_em ? String(p.criado_em).slice(0,10) : null); }
// arquivada que voltou: teve movimento (Agenda, Forms, trilha…) depois de ser arquivada → volta sozinha para a jornada
function voltou(p, cx){ if(!p.arquivada) return false; const u=ultimoMov(p,cx), a=String(p.arquivada_em||"").slice(0,10); return !!(u && a && u>a); }
const fora=(p,cx)=> p.arquivada && !voltou(p,cx);
function ehAntiga(p, cx, tratados){ const h=hojeStr(); if(fora(p,cx) || p.etapa==="gestante") return false;
  if((tratados||cx.tratados||[]).some(d=>d.paciente_id===p.id && d.chave==="triagem" && d.ate && d.ate>h)) return false; // "manter" vale 6 meses
  const u=ultimoMov(p,cx); return !!u && diasEntre(u,h)>=DIAS_ANTIGA; }
// pacientes que entram na jornada (avisos, plano, panorama) e as que vão para revisão
function separar(pacs, cx, tratados){ const ativas=[], revisar=[], arquivadas=[];
  pacs.forEach(p=>{ if(fora(p,cx)) arquivadas.push(p); else if(ehAntiga(p,cx,tratados)) revisar.push({p,ult:ultimoMov(p,cx)}); else ativas.push(p); });
  revisar.sort((a,b)=>String(a.ult||"").localeCompare(String(b.ult||"")));
  return {ativas, revisar, arquivadas}; }
/* ===== CADASTROS DUPLICADOS (mesmo nome ou mesmo telefone) ===== */
const telN=(t)=>{ const d=String(t||"").replace(/\D/g,""); return d.length>=8 ? d.slice(-8) : ""; };
// nome/telefone iguais, mas nascimentos diferentes (os dois preenchidos) = homônimas, não é duplicado
function duplicados(pacs){ const n={}, t={}, out={};
  pacs.forEach(p=>{ const a=norm(p.nome); if(a) (n[a]=n[a]||[]).push(p); const b=telN(p.telefone); if(b) (t[b]=t[b]||[]).push(p); });
  const marca=(g,por)=>{ if(g.length<2) return; g.forEach(p=>{ g.forEach(o=>{ if(o.id===p.id || (p.nascimento && o.nascimento && p.nascimento!==o.nascimento)) return; (out[p.id]=out[p.id]||[]); const j=out[p.id].find(x=>x.p.id===o.id); if(!j) out[p.id].push({p:o,por}); else if(j.por!==por) j.por="nome e telefone"; }); }); };
  Object.values(n).forEach(g=>marca(g,"nome")); Object.values(t).forEach(g=>marca(g,"telefone"));
  return out; }
/* ===== ESTOQUE × AGENDA =====
   Procedimentos marcados nos próximos 14 dias × insumos cujo nome lembra a etapa (ex.: "Intralipid").
   É uma conferência pelo nome: avisa quando o estoque não cobre o que já está agendado. */
function estoqueAlertas(pacs, cx){ const h=hojeStr(), fim=addD(h,14), ets=cx.etapas, out=[];
  if(!(cx.insumos||[]).length) return out;
  const qtd={}; (cx.lotes||[]).forEach(l=>{ if(l.validade && l.validade<h) return; qtd[l.insumo_id]=(qtd[l.insumo_id]||0)+Number(l.quantidade||0); });
  const marc={}; // etapa -> [{p,data}]
  pacs.forEach(p=>{ if(p.etapa==="gestante"||fora(p,cx)) return; const t=calcTrilha(p,cx);
    ets.forEach(e=>{ const c=t.cel[e.id]; if(c && c.st==="agendado" && c.data>=h && c.data<=fim) (marc[e.id]=marc[e.id]||[]).push({p,data:c.data}); }); });
  (cx.insumos||[]).forEach(i=>{ const e=etapaDe(i.nome,ets); if(!e || e===ets[0] || !marc[e.id]) return;
    const pre=marc[e.id].sort((a,b)=>a.data.localeCompare(b.data)), tem=qtd[i.id]||0, min=i.estoque_ideal&&i.vermelho_pct?Math.ceil(i.estoque_ideal*i.vermelho_pct/100):0;
    if(tem < pre.length) out.push({sev:"bad",insumo:i,etapa:e,tem,precisa:pre.length,pacs:pre,titulo:`${i.nome}: ${tem} ${i.unidade||"un"} em estoque para ${pre.length} ${e.nome} marcado(s) até ${dd(fim)}`,porque:`Primeira: ${pre[0].p.nome} em ${dd(pre[0].data)}. Compre/reponha antes.`});
    else if(min && tem-pre.length < min) out.push({sev:"warn",insumo:i,etapa:e,tem,precisa:pre.length,pacs:pre,titulo:`${i.nome}: depois dos ${pre.length} ${e.nome} marcados sobra ${tem-pre.length} ${i.unidade||"un"} (abaixo do mínimo)`,porque:"Já dá para programar a reposição."}); });
  return out; }
/* ===== HOJE (aba padrão de Pacientes e cartão da home) =====
   Todo aviso de avisos() cai em UMA seção — nada se perde:
     vem      cartões de quem vem hoje/amanhã (preparo e confirmação daquela vinda ficam no cartão)
     ligar    contato com a paciente: pós-consulta vencendo/vencido, falta sem remarcar, já dá para agendar, confirmar presença, cobrar preparo
     resolver trabalho interno: sem conduta, etapa atrasada, horário sem baixa, pendência vencida, consulta sem pós-consulta
     prox     o que vence nos próximos dias e ainda não pede ligação
     ajustes  cadastro (telefone, médico, LGPD) e possíveis duplicados
   n = os números do topo da aba Hoje — a home usa exatamente os mesmos. */
const SEC_TIPO={ sem_conduta:"resolver", atrasado:"resolver", sem_baixa:"resolver", pendencia:"resolver", sem_pos:"resolver",
  faltou:"ligar", pos_vencido:"ligar", planejar:"ligar", agendar:"ligar", confirmar:"ligar", preparo:"ligar", parada:"ligar", aguardando:"ligar",
  pend_vence:"prox", cadastro:"ajustes", duplicado:"ajustes" };
function secaoAviso(a){
  if(a.tipo==="pend_vence") return String(a.chave||"").startsWith("posv|") ? "ligar" : "prox";
  if(a.tipo==="preparo" && (a.sev==="prox"||a.sev==="info")) return "prox";
  return SEC_TIPO[a.tipo]||"resolver"; }
const ATRASADA_TIPOS=["atrasado","sem_baixa","pendencia"];
function hoje(pacs, cx, tratados){
  const h=hojeStr(), am=addD(h,1), lista=avisos(pacs,cx,tratados), vem=[];
  pacs.forEach(p=>{ if(p.etapa==="gestante" || fora(p,cx) || ehAntiga(p,cx,tratados)) return;
    const t=calcTrilha(p,cx), prep=preparoDe(p,cx), dias={};
    (cx.ags||[]).filter(a=>mesmaPac(a,p) && (a.data===h||a.data===am) && !["cancelado","faltou","realizado"].includes(a.status)).forEach(a=>{ dias[a.data]=1;
      vem.push({p,t,data:a.data,hora:a.hora||"",oque:a.tipo||"Atendimento",profissional:a.profissional||"",confirmado:a.status==="confirmado",ag:a,falta:prep.falta,av:[]}); });
    // etapa agendada pelo Forms para hoje/amanhã sem horário na Agenda
    (cx.etapas||[]).forEach(e=>{ const c=t.cel[e.id]; if(c && c.st==="agendado" && (c.data===h||c.data===am) && !dias[c.data] && String(c.origem||"").startsWith("Forms")){ dias[c.data]=1;
      vem.push({p,t,data:c.data,hora:c.hora||"",oque:e.nome,profissional:"",confirmado:false,semAgenda:true,falta:prep.falta,av:[]}); } }); });
  vem.sort((a,b)=>(a.data+(a.hora||"99")).localeCompare(b.data+(b.hora||"99")) || a.p.nome.localeCompare(b.p.nome));
  const S={ligar:[],resolver:[],prox:[],ajustes:[]};
  lista.forEach(a=>{ if((a.tipo==="preparo"||a.tipo==="confirmar") && a.ref){ const card=vem.find(v=>v.p.id===a.p.id && v.data===a.ref); if(card){ card.av.push(a); a.secao="vem"; return; } }
    a.secao=a.secaoOrig=secaoAviso(a); });
  // a paciente aparece num cartão só, na seção mais urgente (Resolver > Ligar > Próximos), com todos os avisos dela juntos
  const dest={}; const RK={resolver:0,ligar:1,prox:2};
  lista.forEach(a=>{ if(a.secao==="vem"||a.secao==="ajustes") return; const d=dest[a.p.id]; if(!d || RK[a.secao]<RK[d]) dest[a.p.id]=a.secao; });
  lista.forEach(a=>{ if(a.secao==="vem") return; if(a.secao!=="ajustes") a.secao=dest[a.p.id]; S[a.secao].push(a); });
  const pid=(l)=>new Set(l.map(x=>x.p.id)).size;
  // atrasadas / sem conduta: PACIENTES, pela mesma regra dos filtros de "Todas as pacientes" (situacao)
  const sit={}; pacs.forEach(p=>{ if(fora(p,cx) || ehAntiga(p,cx,tratados)) return; sit[p.id]=situacao(p,cx).k; });
  const ids=(k)=>Object.keys(sit).filter(id=>sit[id]===k);
  return { vem, ...S, todos:lista, sit, n:{ vem:pid(vem), ligar:pid(S.ligar), resolver:pid(S.resolver), semConduta:ids("conduta").length, atrasadas:ids("atrasada").length, total:lista.length,
    faltaPreparo:pid(vem.filter(v=>v.falta.length)) } };
}
/* situação da paciente — o mesmo rótulo em todas as telas (Hoje, Todas as pacientes, ficha, home) */
function situacao(p, cx, t0){ const t=t0||calcTrilha(p,cx), nFalta=preparoDe(p,cx).falta.length;
  if(p.etapa==="gestante") return {k:"alta",txt:"Gestante / alta",cls:""};
  if(!t || !t.prox) return {k:"alta",txt:"Trilha concluída",cls:""};
  if(t.st==="atrasado") return {k:"atrasada",txt:"Atrasada",cls:"bad"};
  if(t.semConduta) return {k:"conduta",txt:"Sem conduta",cls:"bad"};
  if(nFalta>0) return {k:"preparo",txt:"Falta preparo",cls:"warn"};
  if(t.st==="agendado") return {k:"agendada",txt:"Agendada",cls:"blue"};
  return {k:"emdia",txt:"Em dia",cls:"ok"};
}
window.JORNADA={ hoje, situacao, secaoAviso, ATRASADA_TIPOS, ultimaNota:(p,cx)=>(cx.notas||[]).filter(n=>n.paciente_id===p.id).sort((a,b)=>String(b.criado_em).localeCompare(String(a.criado_em)))[0]||null, voltou, semana, preparoDe, proximaVinda, janelaPreparo, ultimoMov, ehAntiga, separar, duplicados, estoqueAlertas, DIAS_ANTIGA, fmtD,  TRILHA_PADRAO, PASSO_H, norm, etapaDe, mesmaPac, calcTrilha, avisos, contatosDe, hojeStr, addD };
})();
