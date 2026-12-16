// The editor never submits a form. Only explicit print and text export leave the page.
(() => {
  'use strict';
  const root = document.getElementById('biodata');
  if (!root) return;
  const strings = {
    en: {
      heading: 'Create your biodata', label: 'Marriage biodata', preview: 'Your preview',
      info: 'Every field is optional. Use a first name or initials. Leave out contact details and home addresses.',
      empty: 'Start with a few details. Blank fields stay off the final page.',
      fields: ['First name or initials', 'Age', 'City or village', 'Mother tongue', 'Education', 'Work', 'About me and my family', 'What I hope for in marriage'],
      print: 'Print or save PDF', text: 'Save as text', clear: 'Clear', confirm: 'Clear all your details?', cancel: 'Keep editing',
      help: 'To make a PDF, choose “Save as PDF” in Print. If your phone has no print option, save the text instead.',
      erased: 'All fields cleared.', ready: 'Your biodata is ready to save.',
      privacy: 'Silarah does not receive your entries. Save a copy before switching languages or leaving.',
    },
    hi: {
      heading: 'अपना बायोडाटा बनाएँ', label: 'शादी का बायोडाटा', preview: 'आपका बायोडाटा',
      info: 'सभी जानकारी वैकल्पिक है। सिर्फ़ पहला नाम या उसके अक्षर लिखें। फ़ोन नंबर और घर का पता न लिखें।',
      empty: 'कुछ जानकारी भरें। खाली जगहें अंतिम पन्ने पर नहीं दिखेंगी।',
      fields: ['पहला नाम या शुरुआती अक्षर', 'उम्र', 'शहर या गाँव', 'मातृभाषा', 'पढ़ाई', 'काम', 'मेरे और मेरे परिवार के बारे में', 'शादी से मेरी उम्मीदें'],
      print: 'प्रिंट करें या PDF सेव करें', text: 'टेक्स्ट सेव करें', clear: 'मिटाएँ', confirm: 'सारी जानकारी मिटाएँ?', cancel: 'लिखना जारी रखें',
      help: 'PDF बनाने के लिए प्रिंट में “PDF के रूप में सेव करें” चुनें। अगर फ़ोन पर प्रिंट नहीं कर सकते तो टेक्स्ट सेव करें।',
      erased: 'सारी जानकारी मिटा दी गई है।', ready: 'आपका बायोडाटा सेव करने के लिए तैयार है।',
      privacy: 'आपकी लिखी जानकारी सिलारह को नहीं भेजी जाती। भाषा बदलने या पेज छोड़ने से पहले एक कॉपी सेव करें।',
    },
    ur: {
      heading: 'اپنا بائیو ڈیٹا بنائیں', label: 'شادی کا بائیو ڈیٹا', preview: 'آپ کا بائیو ڈیٹا',
      info: 'ہر خانہ اختیاری ہے۔ صرف پہلا نام یا ابتدائی حروف لکھیں۔ فون نمبر اور گھر کا پتا نہ لکھیں۔',
      empty: 'کچھ تفصیلات لکھیں۔ خالی خانے آخری صفحے پر نظر نہیں آئیں گے۔',
      fields: ['پہلا نام یا ابتدائی حروف', 'عمر', 'شہر یا گاؤں', 'مادری زبان', 'تعلیم', 'پیشہ', 'میرے اور میرے خاندان کے بارے میں', 'شادی سے میری توقعات'],
      print: 'پرنٹ کریں یا PDF محفوظ کریں', text: 'متن محفوظ کریں', clear: 'مٹائیں', confirm: 'تمام تفصیلات مٹا دیں؟', cancel: 'لکھنا جاری رکھیں',
      help: 'پرنٹ میں PDF کے طور پر محفوظ کرنے کا اختیار چنیں۔ اگر فون پر پرنٹ کی سہولت نہیں تو متن محفوظ کر لیں۔',
      erased: 'تمام تفصیلات مٹا دی گئی ہیں۔', ready: 'آپ کا بائیو ڈیٹا محفوظ کرنے کے لیے تیار ہے۔',
      privacy: 'آپ کی لکھی ہوئی معلومات سلارہ کو نہیں بھیجی جاتیں۔ زبان بدلنے یا صفحہ چھوڑنے سے پہلے ایک نقل محفوظ کر لیں۔',
    },
  };
  const lang = document.documentElement.lang.split('-')[0];
  const s = strings[lang] || strings.en;
  const add = (parent, tag, key, text) => {
    const node = document.createElement(tag);
    if (key) node.className = 'bio-' + key;
    if (text) node.textContent = text;
    parent.append(node);
    return node;
  };
  const button = (parent, label, name, fn) => {
    const b = add(parent, 'button', name, label);
    b.type = 'button';
    b.addEventListener('click', fn);
    return b;
  };
  const edit = add(root, 'div', 'edit');
  const head = add(edit, 'div', 'head');
  const heading = add(head, 'h2', null, s.heading);
  heading.id = 'bio-title';
  root.setAttribute('aria-labelledby', heading.id);
  const info = add(edit, 'p', 'info', s.info);
  info.id = 'bio-advice';
  const fields = add(edit, 'div', 'fields');
  const limits = [40, 12, 44, 38, 72, 72, 210, 210];
  const controls = s.fields.map((title, i) => {
    const label = add(fields, 'label', i > 5 ? 'wide' : 'small');
    add(label, 'span', null, title);
    const el = add(label, i > 5 ? 'textarea' : 'input');
    el.autocomplete = 'off';
    el.dir = 'auto';
    el.maxLength = limits[i];
    el.spellcheck = false;
    if (i === 1) el.inputMode = 'numeric';
    if (i > 5) el.rows = 3;
    el.addEventListener('input', render);
    return el;
  });
  const note = add(edit, 'p', 'notice', s.privacy);
  note.id = 'bio-privacy';
  controls[0].setAttribute('aria-describedby', 'bio-advice bio-privacy');
  const side = add(root, 'div', 'side');
  add(side, 'h3', 'caption', s.preview);
  const paper = add(side, 'div', 'paper');
  const crest = add(paper, 'span', 'crest', '✧');
  crest.setAttribute('aria-hidden', 'true');
  add(paper, 'p', 'title', s.label);
  const name = add(paper, 'div', 'name');
  const empty = add(paper, 'p', 'empty', s.empty);
  const list = add(paper, 'dl', 'list');
  const contents = s.fields.map((title, i) => {
    if (i === 0) return name;
    const row = add(list, 'div', i > 5 ? 'story' : 'detail');
    add(row, 'dt', null, title);
    return add(row, 'dd');
  });
  const actions = add(side, 'div', 'actions');
  const print = button(actions, s.print, 'print', () => {
    if (values().some(Boolean)) window.print();
  });
  const download = button(actions, s.text, 'text', () => {
    const rows = values().map((v, i) => v && (s.fields[i] + '\r\n' + v)).filter(Boolean);
    if (!rows.length) return;
    const file = new Blob(['\uFEFF', s.label, '\r\n\r\n', rows.join('\r\n\r\n')], {type:'text/plain;charset=utf-8'});
    const url = URL.createObjectURL(file);
    const a = add(side, 'a');
    a.download = 'biodata-' + lang + '.txt';
    a.href = url;
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 15000);
  });
  add(side, 'p', 'help', s.help);
  const status = add(side, 'span', 'status');
  status.setAttribute('role', 'status');
  const prompt = add(edit, 'div', 'confirm');
  prompt.hidden = true;
  const clear = button(head, s.clear, 'clear', () => {
    prompt.hidden = false;
    head.after(prompt);
    cancel.focus();
  });
  const promptText = add(prompt, 'strong', null, s.confirm);
  promptText.id = 'bio-clear-question';
  prompt.setAttribute('role', 'group');
  prompt.setAttribute('aria-labelledby', promptText.id);
  const cancel = button(prompt, s.cancel, 'cancel', () => {
    prompt.hidden = true;
    clear.focus();
  });
  button(prompt, s.clear, 'erase', () => {
    reset();
    status.textContent = s.erased;
    controls[0].focus();
  });
  function values() {
    return controls.map(el => el.value.trim().replace(/\s+/gu, ' '));
  }
  function reset() {
    controls.forEach(el => { el.value = ''; });
    prompt.hidden = true;
    render();
  }
  function render() {
    const data = values();
    const filled = data.some(Boolean);
    data.forEach((v, i) => {
      const field = contents[i];
      field.textContent = v;
      field.dir = 'auto';
      (i ? field.parentNode : field).hidden = !v;
    });
    empty.hidden = filled;
    if (filled && print.disabled) status.textContent = s.ready;
    if (!filled) status.textContent = '';
    print.disabled = download.disabled = clear.disabled = !filled;
  }
  window.addEventListener('pagehide', reset);
  window.addEventListener('pageshow', e => { if (e.persisted) reset(); });
  render();
  root.hidden = false;
})();
