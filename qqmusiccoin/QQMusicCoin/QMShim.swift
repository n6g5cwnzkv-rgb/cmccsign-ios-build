//
//  QMShim.swift — 注入到金币中心 H5 的控制脚本（CoinPilot 等价任务驱动）
//  策略：识别任务按钮 → 依服务端 Progress 判定完成 → 领奖 → 下一任务；视频无填充回退文字广告通道。
//
import Foundation

enum QMShim {
    /// 在文档开始时注入：提供 window.__qm 控制对象与自动任务循环。
    static let source: String = """
(function(){
  if(window.__qmInstalled) return; window.__qmInstalled = true;
  var L = function(m){ try{ window.webkit && window.webkit.messageHandlers &&
    window.webkit.messageHandlers.qm && window.webkit.messageHandlers.qm.postMessage(String(m)); }catch(e){} };
  var S = { running:false, speed:1200, mode:'adfirst', round:0, done:0, lastCoin:null };

  // 任务按钮文案（与官方 H5 bundle 一致）
  var LABELS = ['看视频领金币','看广告领金币','看视频得金币','领金币','赚金币'];
  var RE = /看视频|看广告|领金币|赚金币/;

  function clickable(el){
    if(!el) return false;
    var r = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
    return !!r && r.width>0 && r.height>0;
  }
  // 找到第一个"未完成"的任务按钮（DOM 文案判定，服务端 Progress 由页面自身维护）
  function findTaskButton(){
    var all = document.querySelectorAll('button,div,span,a');
    var candidates = [];
    for(var i=0;i<all.length;i++){
      var el = all[i];
      if(!clickable(el)) continue;
      var t = (el.textContent||'').trim();
      if(t.length>0 && t.length<40 && (LABELS.indexOf(t)>=0 || RE.test(t))){
        // 跳过明确已完成/置灰
        var cls = (el.className||'') + ' ' + (el.parentElement&&el.parentElement.className||'');
        if(/disabled|finished|done|gray/i.test(cls)) continue;
        candidates.push({el:el, t:t, y:el.getBoundingClientRect().top});
      }
    }
    // 优先"看视频/看广告"广告任务（CoinPilot: adfirst），其次普通领金币
    candidates.sort(function(a,b){
      var aa = /视频|广告/.test(a.t)?0:1, bb = /视频|广告/.test(b.t)?0:1;
      if(S.mode==='adfirst') return aa-bb || a.y-b.y;
      return bb-aa || a.y-b.y;
    });
    return candidates[0]||null;
  }

  function coinValue(){
    var el = document.querySelector('.coin_item_detail_num, [class*=coin] [class*=num]');
    if(!el) return null;
    var n = parseInt((el.textContent||'').replace(/[^0-9]/g,''),10);
    return isNaN(n)?null:n;
  }

  function tick(){
    try{
      if(!S.running) return;
      S.round++;
      var cv = coinValue();
      if(cv!=null){
        if(S.lastCoin!=null && cv>S.lastCoin){ S.done++; L('[金币] '+S.lastCoin+' -> '+cv+' (+'+(cv-S.lastCoin)+')'); }
        S.lastCoin = cv;
      }
      var b = findTaskButton();
      if(b){
        L('[任务] 点击 ' + b.t);
        b.el.click();
      } else {
        // 广告观看/落地页：关闭按钮尝试
        var closes = document.querySelectorAll('[class*=close],[aria-label*=关闭],.close-btn');
        for(var i=0;i<closes.length;i++){ if(clickable(closes[i])){ closes[i].click(); break; } }
        if(S.round%10===0) L('[等待] 无可执行任务，轮询中…');
      }
      // 触发官方刷新
      try{ if(window.Music&&Music.client&&Music.client.trigger) Music.client.trigger('refreshCoin',{source:'qmmobile'}); }catch(e){}
    }catch(e){ L('[异常] '+String(e)); }
    setTimeout(tick, S.speed);
  }

  window.__qm = {
    start: function(opts){
      opts=opts||{};
      if(opts.speed) S.speed = Math.max(300, opts.speed|0);
      if(opts.mode) S.mode = opts.mode;
      if(S.running) return 'already';
      S.running=true; L('[引擎] 已启动 模式='+S.mode+' 间隔='+S.speed+'ms');
      setTimeout(tick, 800);
      return 'started';
    },
    stop: function(){ S.running=false; L('[引擎] 已停止 共完成 '+S.done+' 次'); return 'stopped'; },
    status: function(){ return JSON.stringify({running:S.running,round:S.round,done:S.done,coin:S.lastCoin,mode:S.mode}); },
    // 手动点击首个任务（供自定义版面板按钮）
    tap: function(){ var b=findTaskButton(); if(b){b.el.click(); return b.t;} return 'none'; },
    // 视频无填充时回退文字广告通道：点击非视频类领金币
    fallbackTextAd: function(){
      var all=document.querySelectorAll('button,div,span,a'), c=null;
      for(var i=0;i<all.length;i++){var el=all[i],t=(el.textContent||'').trim();
        if(clickable(el)&&(t==='领金币'||t==='赚金币')){c=el;break;}}
      if(c){c.click(); L('[回退] 文字广告通道 领金币'); return 'ok';}
      return 'none';
    }
  };
  L('[系统] QM 任务引擎已注入');
})();
"""
}
