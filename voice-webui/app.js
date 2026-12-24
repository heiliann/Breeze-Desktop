"use strict";
const $ = id => document.getElementById(id);
const VOICE_DEFAULT = $('tts-style').value;
const history = [];
let ttsBlobUrl = null;
let chatBlobUrl = null;

async function apiJson(url, data) {
  let response;
  try {
    response = await fetch(url, {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(data),
    });
  } catch (e) { throw new Error('网络连接失败。请检查本地 Web UI 服务是否仍在运行。'); }
  if (!response.ok) {
    let err = {};
    try { err = await response.json(); } catch (_) {}
    throw new Error(typeof err.detail === 'string' ? err.detail : `请求失败：${response.status}`);
  }
  return response;
}

async function refreshStatus() {
  try {
    const res = await fetch('/api/status');
    if (!res.ok) throw new Error('获取服务状态失败');
    const s = await res.json();
    $('tts-dot').className = `dot ${s.tts_running ? 'good' : 'bad'}`;
    $('llm-dot').className = `dot ${s.llm_configured ? 'good' : 'bad'}`;
    $('tts-state').textContent = s.tts_running ? '已连接' : '未启动';
    $('llm-state').textContent = s.llm_configured ? '已配置' : '未配置';
    $('llm-name').textContent = s.llm_model;
    $('page-notice').textContent = s.model_on_disk === false ? '本地模型路径不存在' : '';
  } catch (e) {
    $('tts-state').textContent = '检测失败';
    $('llm-state').textContent = '检测失败';
  }
}

function setAudio(which, blob) {
  const player = $(which === 'tts' ? 'tts-player' : 'chat-player');
  const anchor = $(which === 'tts' ? 'tts-download' : 'chat-download');
  if (which === 'tts' && ttsBlobUrl) URL.revokeObjectURL(ttsBlobUrl);
  if (which === 'chat' && chatBlobUrl) URL.revokeObjectURL(chatBlobUrl);
  const url = URL.createObjectURL(blob);
  if (which === 'tts') ttsBlobUrl = url; else chatBlobUrl = url;
  player.src = url;
  anchor.href = url;
  anchor.classList.remove('disabled');
  return player;
}

async function synthesize(text, instruction) {
  const response = await apiJson('/api/speech', {text, instruction});
  return await response.blob();
}

function setBusy(button, busy, label) {
  button.disabled = busy;
  button.textContent = busy ? '处理中…' : label;
}

$('tts-text').addEventListener('input', e => $('tts-count').textContent = e.target.value.length);
$('tts-count').textContent = $('tts-text').value.length;
$('tts-generate').addEventListener('click', async () => {
  const btn = $('tts-generate'), text = $('tts-text').value.trim();
  $('tts-error').textContent = '';
  if (!text) { $('tts-error').textContent = '请先输入文字。'; return; }
  setBusy(btn, true, '♫ 生成语音');
  $('tts-result-msg').textContent = '正在通过本地模型合成音频…';
  try {
    const player = setAudio('tts', await synthesize(text, $('tts-style').value));
    $('tts-result-msg').textContent = '已生成。可播放或下载 WAV';
    try { await player.play(); } catch (_) { /* Safari may block autoplay */ }
  } catch (e) {
    $('tts-error').textContent = e.message;
    $('tts-result-msg').textContent = '生成失败，请检查服务状态';
  } finally { setBusy(btn, false, '♫ 生成语音'); }
});

function addMessage(role, content) {
  const el = document.createElement('div');
  el.className = 'message ' + role;
  el.textContent = content;
  $('chat-messages').appendChild(el);
  $('chat-messages').scrollTop = $('chat-messages').scrollHeight;
}

$('chat-form').addEventListener('submit', async event => {
  event.preventDefault();
  const text = $('chat-input').value.trim();
  if (!text) return;
  const btn = $('chat-send');
  $('chat-error').textContent = '';
  setBusy(btn, true, '发送 ↗');
  addMessage('user', text);
  $('chat-input').value = '';
  try {
    const response = await apiJson('/api/chat', {
      message: text,
      history: history.slice(-12),
      system_prompt: $('system-prompt').value,
    });
    const data = await response.json();
    addMessage('assistant', data.answer);
    history.push({role:'user', content: text}, {role:'assistant', content: data.answer});
    if ($('auto-speech').checked) {
      try {
        const blob = await synthesize(data.answer.slice(0, 1000), $('chat-style').value);
        const player = setAudio('chat', blob);
        try { await player.play(); } catch (_) { /* manual playback available */ }
      } catch (e) { $('chat-error').textContent = '文字回复成功，但语音失败：' + e.message; }
    }
  } catch (e) {
    $('chat-error').textContent = '聊天失败：' + e.message;
    // Keep typed text for quick retry without duplicating prior history.
    $('chat-input').value = text;
  } finally { setBusy(btn, false, '发送 ↗'); }
});

$('chat-input').addEventListener('keydown', event => {
  if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) {
    event.preventDefault();
    $('chat-form').requestSubmit();
  }
});
$('clear-chat').addEventListener('click', () => {
  history.length = 0;
  $('chat-messages').replaceChildren();
  addMessage('assistant', '新对话开始啦。');
  $('chat-error').textContent = '';
});

document.querySelectorAll('.nav').forEach(btn => {
  btn.addEventListener('click', () => {
    document.querySelectorAll('.nav').forEach(n => n.classList.remove('active'));
    btn.classList.add('active');
    const isTTS = btn.dataset.tab === 'tts';
    $('tts-page').classList.toggle('hidden', !isTTS);
    $('chat-page').classList.toggle('hidden', isTTS);
    $('crumb').textContent = isTTS ? '语音工作台' : 'AI 语音聊天';
  });
});
$('refresh-status').addEventListener('click', refreshStatus);
refreshStatus();
