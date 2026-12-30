/*
 * Wujie 1.1 | Local request assembly, without HTTP, storage or preset execution.
 * Text inputs, identifiers, and the connection's authorized tool definitions
 * are supplied by the host. Provider adaptation belongs after assembly.
 */
var WujiePreset = (function () {
  'use strict';
  function check(b, message) { if (!b) throw new Error(message); }
  function own(obj,k) { return Object.prototype.hasOwnProperty.call(obj,k); }
  function expand(text, vars) {
    check(typeof text === 'string','预设模板应为文本');
    return text.replace(/\{\{([^{}]+)\}\}/g,function (match,k) {
      return own(vars,k) ? String(vars[k]) : match;
    });
  }
  function scopeFor(profile, input) {
    var cfg=profile.memory, scope=input.scope||{};
    if(!cfg.read) return [];
    return (input.memories||[]).filter(function(m) {
      return cfg.match.every(function(k){
        return own(scope,k) && scope[k]!=null && scope[k]!=='' && own(m,k) && scope[k]===m[k];
      });
    }).map(function(m){ check(typeof m.content==='string','记忆内容格式错误');return m.content; });
  }
  function getTools(profile,definitions) {
    var tools=[], decisions=[], seen=new Set();
    for(var d of definitions){
      check(d && d.type==='function' && d.function && typeof d.function.name==='string' && d.function.name.length,'工具定义缺少名称');
      var name=d.function.name;
      check(!seen.has(name),'重复工具 '+name);
      seen.add(name);
      var policy=own(profile.tools.overrides,name)?profile.tools.overrides[name]:profile.tools.default;
      check(['auto','ask','off'].indexOf(policy)>=0,'工具策略无法识别 '+name);
      decisions.push({name:name,mode:policy});
      if(policy!=='off') tools.push(d);
    }
    return {tools:tools,decisions:decisions};
  }
  function compile(config,input) {
    check(config.schema==='wujie.presets/1.1','不支持的配置版本');
    check(own(config.profiles,config.activeProfile),'缺少选定配置');
    var p=config.profiles[config.activeProfile], macros=input.macros||{};
    check(typeof input.model==='string' && input.model.length>0,'未指定模型');
    var parts=[],trace=[],skipped=[],mem=scopeFor(p,input);
    var counters={fixed:0,markers:0,matchedMemories:mem.length,history:0};
    var messages=[],injected=false;
    function add(role,text,ref,merge) {
      check(typeof text==='string','缺少文本 '+ref);
      if(text.length===0) return;
      check(typeof role==='string'&&role.length>0,'缺少消息角色 '+ref);
      var last=messages[messages.length-1];
      if(merge && last && last.role===role && parts[parts.length-1]===true){
        last.content+='\n\n'+text;
      }else{
        messages.push({role:role,content:text});parts.push(merge);
      }
      trace.push({id:ref,role:role,message:messages.length-1,characters:Array.from(text).length});
    }
    function injectHistory(){
      check(!injected,'历史槽位重复');injected=true;
      if(mem.length) add(p.memory.role,expand(p.memory.template,Object.assign({},macros,{records:mem.join('\n')})),'@memory',true);
      var seen=new Map();
      check(input.current && input.current.role==='user' && input.current.id,'本例需要有编号的当前用户消息');
      function accept(m,now){
        check(m && typeof m.id==='string' && m.id && typeof m.content==='string' && m.content.length,'历史消息需要编号和原文');
        check(m.role==='user'||m.role==='assistant','示例只接收已完成的文本轮次');
        if(seen.has(m.id)){
          var prev=seen.get(m.id);
          check(prev.content===m.content && prev.role===m.role,'消息编号冲突 '+m.id);
          return;
        }
        seen.set(m.id,m);
        var text=m.role==='user'?expand(now?p.history.current:p.history.previous,Object.assign({},macros,{text:m.content})):m.content;
        add(m.role,text,'@'+(now?'current':'past')+'/'+m.id,false);
        counters.history++;
      }
      for(var h of (input.history||[])){
        if(h.id===input.current.id){
          check(h.role===input.current.role && h.content===input.current.content,'当前消息编号冲突');
          continue;
        }
        accept(h,false);
      }
      accept(input.current,true);
    }
    if(p.identity) add('system',expand(p.identity,macros),'@identity',true);
    for(var q of p.instructions) if(q.enabled) add(q.role,expand(q.content,macros),'@rule/'+q.id,true);
    if(p.source===null){
      injectHistory();
    }else{
      check(own(config.sources,p.source),'预设源不存在');
      var src=config.sources[p.source], defs=new Map(),orderIds=new Set();
      for(var item of src.prompts){
        check(!defs.has(item.identifier),'条目标识重复 '+item.identifier);
        defs.set(item.identifier,item);
      }
      var group=src.prompt_order.filter(function(r){return r.character_id===p.orderId;});
      check(group.length===1,'无法唯一确定顺序表');
      if(p.styleChoice!==null) check(p.styleCandidates.indexOf(p.styleChoice)>=0,'主文风不在候选表中');
      var selected=false;
      for(var slot of group[0].order){
        var id=slot.identifier,entry=defs.get(id);
        check(entry,'顺序表指向缺失条目 '+id);
        check(!orderIds.has(id),'顺序表重复 '+id);orderIds.add(id);
        var on=own(p.overrides,id)?p.overrides[id]:slot.enabled;
        check(typeof on==='boolean','启用值格式错误 '+id);
        if(!on){skipped.push({id:id,reason:'disabled'});continue;}
        if(p.styleChoice!==null && p.styleCandidates.indexOf(id)>=0){
          if(p.styleChoice!==id){skipped.push({id:id,reason:'not_selected'});continue;}
          selected=true;
        }
        if(entry.marker){
          counters.markers++;
          if(id===p.history.slot){injectHistory();continue;}
          var value=input.slots && own(input.slots,id)?input.slots[id]:'';
          if(value) add(entry.role||'system',expand(value,macros),id,true);
          else skipped.push({id:id,reason:'empty_slot'});
        }else{
          check(!entry.injection_position && !(entry.injection_trigger||[]).length,'本样件尚未适配深度或条件条目 '+id);
          counters.fixed++;
          add(entry.role,expand(entry.content,macros),id,true);
        }
      }
      if(p.styleChoice!==null)check(selected,'指定文风尚未开启');
    }
    check(injected,'未找到已启用的聊天记录槽位');
    var toolInfo=getTools(p,input.authorizedTools||[]);
    var request={model:input.model,stream:input.stream,messages:messages};
    if(toolInfo.tools.length) request.tools=toolInfo.tools;
    if(p.limits.responseTokens!=null) request.max_completion_tokens=p.limits.responseTokens;
    var policy={tools:toolInfo.decisions,limits:p.limits,memoryWrite:p.memory.write,retry:p.retry,output:p.output||null};
    return {request:request,policy:policy,audit:{profile:config.activeProfile,counts:counters,parts:trace,skipped:skipped}};
  }
  // Plan only. Authorizations, receipts and costs come from a trusted host.
  function plan(policy, facts) {
    var lim=policy.limits;
    if(facts.cancelled) return 'cancelled';
    if(facts.receipt==='completed') return 'reuse';
    if(facts.receipt==='pending') return 'poll';
    if(facts.receipt==='unknown') return policy.retry.uncertainExternalResult;
    if(facts.receipt==='failed' && !facts.explicitRetry) return policy.retry.onConfirmedFailure;
    if(facts.kind==='model'){
      if(lim.modelCalls!=null && !(facts.modelCalls<lim.modelCalls))return 'modelBudget';
    }else{
      check(facts.kind==='tool','未知调用类型');
      var rule=policy.tools.find(function(e){return e.name===facts.name;});
      if(!rule) return 'notConnected';
      if(rule.mode==='off')return 'off';
      if(lim.toolCalls!=null && !(facts.toolCalls<lim.toolCalls))return 'toolBudget';
      if(rule.mode==='ask' && !facts.confirmed) return 'ask';
    }
    if(lim.spend!=null && !(typeof facts.projectedSpend==='number' && facts.projectedSpend<=lim.spend))return 'costCheck';
    return 'ready';
  }
  return {compile:compile,plan:plan};
}());
function wjCompileJSON(presetJSONString,inputJSONString) {
  return JSON.stringify(WujiePreset.compile(JSON.parse(presetJSONString), JSON.parse(inputJSONString)));
}
function wjPlanJSON(policyJSONString,factsJSONString) {
  return WujiePreset.plan(JSON.parse(policyJSONString),JSON.parse(factsJSONString));
}
if(typeof module!=='undefined' && module.exports) module.exports=WujiePreset;
