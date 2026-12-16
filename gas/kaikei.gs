/**
 * gait 会計連携（script.google.com で新しいプロジェクトを作って貼り付ける。シート付属のプロジェクトには貼らない：既存の doGet とぶつかるため）
 *
 * できること
 *  - 予約アプリの「🧾 会計」タブから送った売上・経費を「令和N年 売り上げ」シートに1行追加
 *  - 「固定費」シートに書いた家賃などを、毎月の計上日に自動で追加（二重登録しない）
 *  - 今日の売上・今月の収入/支出/経費/利益を予約アプリに返す
 *
 * 初回だけ：関数「setup」を実行 →「アプリ連携」シートに合言葉が出る → デプロイ（ウェブアプリ）
 * 合言葉はこのファイルには書かない（GitHub が公開のため）。スクリプトのプロパティに保存される。
 */

const TZ = 'Asia/Tokyo';
// スプレッドシート「gait」のID（単独プロジェクトから開く。シートに紐づけたプロジェクトには貼らない）
const SPREADSHEET_ID = '18RRVxqLwBPFlOusqarX46K2sbddM0hr28W5M9k75l_c';
function ss_() { return SpreadsheetApp.openById(SPREADSHEET_ID); }
const EXPENSE_CATS = ['水道光熱費','旅費交通費','通信費','広告宣伝費','接待交際費','損害保険料','修繕費','消耗品','外注工賃','雑費','地代家賃','租税公課'];
const PAY_METHODS = ['現金','クレカ','PayPay','銀行振込','paypay送金'];
const OWNER_MAIL = 'shutogait@gmail.com';   // 予約・新規登録の通知メールの宛先

// エディタで「notifyTest」を選んで実行 → メール送信の権限を許可すると、通知が動くようになる
function notifyTest() {
  return notifyOwner_({ kind: 'テスト通知', name: 'テスト 太郎', tel: '09000000000', menu: '整体×ピラティス', staff: '宗田 修斗',
    when: new Date(Date.now() + 86400000).toISOString(), channel: 'web', note: '通知の動作テストです' });
}

/* ---------- 初回セットアップ ---------- */
function setup() {
  const ss = ss_();
  const props = PropertiesService.getScriptProperties();
  let token = props.getProperty('TOKEN');
  if (!token) {
    token = Utilities.getUuid().replace(/-/g, '').slice(0, 20);
    props.setProperty('TOKEN', token);
  }

  // 固定費シート（無ければ作る。金額はあとで自由に書き換えてOK）
  let fx = ss.getSheetByName('固定費');
  if (!fx) {
    fx = ss.insertSheet('固定費');
    fx.getRange(1, 1, 1, 6).setValues([['有効(○)', '内容', '支払方法', '金額', '計上日(日)', 'メモ']]);
    fx.getRange(2, 1, 1, 6).setValues([['○', '家賃', '銀行振込', 187330, 27, '家賃・共益費・駐車場（1〜4月の実績額）']]);
    fx.setFrozenRows(1);
    fx.getRange('A1:F1').setFontWeight('bold').setBackground('#e6f5ee');
    fx.setColumnWidth(2, 200); fx.setColumnWidth(6, 320);
  }

  // 手数料シート（支払方法ごとの決済手数料率。％で書く。ここを直せば次の記録から反映）
  let fee = ss.getSheetByName('手数料');
  if (!fee) {
    fee = ss.insertSheet('手数料');
    fee.getRange(1, 1, 6, 3).setValues([
      ['支払方法', '手数料率(%)', 'メモ'],
      ['現金', 0, ''],
      ['クレカ', 3.24, 'Airペイ（カード）。契約の料率に合わせて直してください'],
      ['PayPay', 1.98, 'PayPay店頭QR。契約の料率に合わせて直してください'],
      ['銀行振込', 0, '受け取り側の手数料がある場合は金額ではなく％で'],
      ['paypay送金', 0, '手数料無料'],
    ]);
    fee.setFrozenRows(1);
    fee.getRange('A1:C1').setFontWeight('bold').setBackground('#e6f5ee');
    fee.setColumnWidth(3, 360);
  }

  // 連携情報シート
  let ap = ss.getSheetByName('アプリ連携');
  if (!ap) ap = ss.insertSheet('アプリ連携');
  ap.getRange(1, 1, 4, 2).setValues([
    ['合言葉', token],
    ['使い方', '予約アプリ → オーナー画面 → 🧾会計 → ⚙️連携設定 に、ウェブアプリのURLとこの合言葉を1回だけ貼り付けてください'],
    ['注意', 'この合言葉は人に見せないでください（知っている人は売上シートに書き込めます）'],
    ['更新', Utilities.formatDate(new Date(), TZ, 'yyyy/MM/dd HH:mm')],
  ]);
  ap.getRange('A1:A4').setFontWeight('bold');

  // 毎朝6時に「今日が計上日の固定費」を追加するトリガー（重複作成しない）
  const has = ScriptApp.getProjectTriggers().some(t => t.getHandlerFunction() === 'postFixedCosts');
  if (!has) ScriptApp.newTrigger('postFixedCosts').timeBased().everyDays(1).atHour(6).inTimezone(TZ).create();

  return token;
}

/* ---------- 受け口 ---------- */
function doGet(e) {
  const p = (e && e.parameter) || {};
  // Googleカレンダーの「埋まっている時間」だけを返す（予定名は返さない）→ 予約ページがその場で×にする
  if (p.action === 'busy') return json_(busy_(p.from, p.to));
  if (!auth_(p.token)) return json_({ ok: false, error: '合言葉が違います' });
  if (p.action === 'events') return json_(events_(p.from, p.to));   // オーナー画面用（予定名つき）
  if (p.action === 'summary') return json_(summary_());
  if (p.action === 'setup')   { setup(); return json_({ ok: true, setup: true }); }   // 手数料シートなどを後から追加するとき用
  return json_({ ok: true, hello: 'gait 会計連携' });
}

function doPost(e) {
  let b = {};
  try { b = JSON.parse(e.postData.contents || '{}'); } catch (err) { return json_({ ok: false, error: 'データの形が不正です' }); }
  if (!auth_(b.token)) return json_({ ok: false, error: '合言葉が違います' });
  const lock = LockService.getScriptLock();
  lock.waitLock(20000);
  try {
    if (b.action === 'sale')    return json_(addSale_(b));
    if (b.action === 'expense') return json_(addExpense_(b));
    if (b.action === 'notify')  return json_(notifyOwner_(b));
    if (b.action === 'receipt') return json_(addReceipt_(b));
    return json_({ ok: false, error: '不明な操作です' });
  } catch (err) {
    return json_({ ok: false, error: String(err.message || err) });
  } finally {
    lock.releaseLock();
  }
}

/* ---------- Googleカレンダーとの即時連動（ダブルブッキング防止） ----------
 * 予約ページ・会員アプリが空き枠を出すとき／予約を確定する直前に、ここへ問い合わせる。
 * カレンダーに予定を書いた瞬間から、その時間は予約できなくなる（15分待たない）。
 *  ・終日の予定は対象外（祝日・誕生日などで1日つぶれないように）
 *  ・「予定なし（空き時間）」に設定した予定も対象外（サービス「Google Calendar API」を追加したとき）
 */
const BUSY_CAL_ID = 'primary';
function rangeOf_(from, to) {
  const a = new Date(from), b = new Date(to);
  if (isNaN(a) || isNaN(b) || b <= a) throw new Error('期間が不正です');
  if (b - a > 62 * 86400000) throw new Error('期間が長すぎます');
  return [a, b];
}
function busy_(from, to) {
  try {
    const [a, b] = rangeOf_(from, to);
    const ck = 'busy_' + a.getTime() + '_' + b.getTime();
    const cache = CacheService.getScriptCache();
    const hit = cache.get(ck);
    if (hit) return { ok: true, busy: JSON.parse(hit), cached: true };
    let out = [];
    if (typeof Calendar !== 'undefined' && Calendar.Freebusy) {
      const r = Calendar.Freebusy.query({ timeMin: a.toISOString(), timeMax: b.toISOString(), timeZone: TZ, items: [{ id: BUSY_CAL_ID }] });
      const cal = (r.calendars || {})[BUSY_CAL_ID] || {};
      out = (cal.busy || []).map(x => ({ s: x.start, e: x.end }));
    } else {
      CalendarApp.getDefaultCalendar().getEvents(a, b).forEach(ev => {
        if (ev.isAllDayEvent()) return;
        out.push({ s: ev.getStartTime().toISOString(), e: ev.getEndTime().toISOString() });
      });
    }
    cache.put(ck, JSON.stringify(out), 20);   // 20秒だけ覚える（連続アクセス対策）
    return { ok: true, busy: out };
  } catch (err) {
    return { ok: false, error: String(err.message || err), busy: [] };
  }
}
function events_(from, to) {
  const [a, b] = rangeOf_(from, to);
  const list = CalendarApp.getDefaultCalendar().getEvents(a, b).map(ev => ({
    id: ev.getId(), title: ev.getTitle() || '（無題）', allDay: ev.isAllDayEvent(),
    s: ev.getStartTime().toISOString(), e: ev.getEndTime().toISOString(),
    loc: ev.getLocation() || '',
  }));
  return { ok: true, events: list };
}
// エディタで「calendarTest」を実行 → カレンダーの権限を許可（最初の1回だけ）
function calendarTest() {
  const now = new Date();
  return busy_(now.toISOString(), new Date(now.getTime() + 7 * 86400000).toISOString());
}

/* ---------- 売上（または固定費などの支出）を A〜G 列に1行追加 ---------- */
function addSale_(b) {
  const amount = Math.round(Number(b.amount));
  if (!amount || amount < 0) throw new Error('金額を入れてください');
  if (PAY_METHODS.indexOf(b.method) < 0) throw new Error('支払方法が不正です');
  const d = parseDate_(b.date) || new Date();
  const name = String(b.customer || '').trim();
  const content = String(b.content || '').trim() + (name ? '(' + name : '');   // 既存の書き方「パーソナル(伊藤」に合わせる
  const isExpense = b.kind === 'out';
  const fee = isExpense ? 0 : Math.round(amount * feeRate_(b.method));   // 決済手数料は同じ行の「支出」に入れる → 利益＝手取り
  // 月謝など「月に1回だけ」入れたいもの：同じ月に同じ内容＋お名前の行があれば入れない
  if (b.once) {
    const sh = salesSheet_(d);
    const last = sh.getLastRow();
    if (last >= 3) {
      const rows = sh.getRange(3, 1, last - 2, 3).getValues();
      const once = String(b.once);
      const hit = rows.some(r => {
        const k = key_(r[0]); if (!k || String(r[2]).trim() !== content) return false;
        return /^\d{4}-\d{2}$/.test(once) ? k.slice(0, 7) === once : k.slice(0, 4) === once.slice(0, 4);   // 月謝は同じ月、期謝などは同じ年で判定
      });
      if (hit) return { ok: true, dup: true, saved: { date: fmt_(d), content: content, amount: amount } };
    }
  }
  appendMainRow_(salesSheet_(d), [
    d, b.method, content, String(b.source || ''), String(b.category || (isExpense ? '支払い' : '')),
    isExpense ? 0 : amount, isExpense ? amount : fee,
  ]);
  return { ok: true, saved: { date: fmt_(d), content: content, amount: amount, fee: fee } };
}

/* ---------- 予約・新規登録の通知メール（Supabase のトリガーから呼ばれる） ---------- */
function notifyOwner_(b) {
  const to = OWNER_MAIL;
  const kind = String(b.kind || 'お知らせ');
  const name = String(b.name || '（名前なし）');
  const lines = [];
  if (b.when) {
    const d = new Date(b.when);
    const wd = ['日','月','火','水','木','金','土'][Number(Utilities.formatDate(d, TZ, 'u')) % 7];
    lines.push('日時：' + Utilities.formatDate(d, TZ, 'M/d') + '（' + wd + '）' + Utilities.formatDate(d, TZ, 'H:mm') + '〜');
  }
  lines.push('お名前：' + name + ' さん');
  if (b.tel)     lines.push('電話：' + b.tel);
  if (b.menu)    lines.push('メニュー：' + b.menu);
  if (b.staff)   lines.push('担当：' + b.staff);
  if (b.channel) lines.push('経路：' + ({app:'会員アプリ', web:'予約ページ', line:'LINE'}[b.channel] || b.channel));
  if (b.note)    lines.push('ご要望：' + b.note);
  if (b.created_at) lines.push('登録：' + b.created_at);
  lines.push('');
  lines.push('▶ オーナー画面で確認：https://shutogait-create.github.io/gait-demo/owner.html');
  const subject = '【gait】' + kind + '：' + name + ' さん' + (b.when ? '（' + Utilities.formatDate(new Date(b.when), TZ, 'M/d H:mm') + '〜）' : '');
  MailApp.sendEmail({ to: to, subject: subject, body: lines.join('\n'), name: 'gait 予約アプリ' });
  return { ok: true, sent: to };
}

/* ---------- 経費を費目ごとの4列ブロック（日付・場所・事柄・金額）に追加 ---------- */
function addExpense_(b) {
  const amount = Math.round(Number(b.amount));
  if (!amount || amount < 0) throw new Error('金額を入れてください');
  if (EXPENSE_CATS.indexOf(b.cat) < 0) throw new Error('費目が不正です');
  const d = parseDate_(b.date) || new Date();
  const sh = salesSheet_(d);
  const col = headerCol_(sh, b.cat);                 // 金額の列（1始まり）
  if (!col || col < 4) throw new Error('「' + b.cat + '」の列が見つかりません');
  const dateCol = col - 3;
  const row = firstEmptyRow_(sh, dateCol, 3);
  const above = row > 3 ? row - 1 : 3;
  sh.getRange(above, dateCol, 1, 4).copyTo(sh.getRange(row, dateCol, 1, 4), SpreadsheetApp.CopyPasteType.PASTE_FORMAT, false);
  sh.getRange(row, dateCol, 1, 4).setValues([[d, String(b.place || ''), String(b.memo || ''), amount]]);
  return { ok: true, saved: { date: fmt_(d), cat: b.cat, amount: amount } };
}

/* ---------- 固定費：毎朝のトリガーで、今日が計上日のものを追加 ---------- */
function postFixedCosts() {
  const ss = ss_();
  const fx = ss.getSheetByName('固定費');
  if (!fx || fx.getLastRow() < 2) return;
  const today = new Date();
  const day = Number(Utilities.formatDate(today, TZ, 'd'));
  const ym = Utilities.formatDate(today, TZ, 'yyyy-MM');
  const lastDay = new Date(today.getFullYear(), today.getMonth() + 1, 0).getDate();
  const props = PropertiesService.getScriptProperties();
  fx.getRange(2, 1, fx.getLastRow() - 1, 6).getValues().forEach((r, i) => {
    const [on, content, method, amount, postDay] = r;
    if (String(on).trim() !== '○' || !content || !amount) return;
    const target = Math.min(Number(postDay) || 1, lastDay);       // 31日指定でも月末に計上
    if (day !== target) return;
    const key = 'fixed_' + ym + '_' + (i + 2) + '_' + content;
    if (props.getProperty(key)) return;                           // 同じ月に二重計上しない
    appendMainRow_(salesSheet_(today), [today, PAY_METHODS.indexOf(method) >= 0 ? method : '銀行振込', String(content), '', '支払い', 0, Math.round(Number(amount))]);
    props.setProperty(key, '1');
  });
}

/* ---------- 今日・今月の数字 ---------- */
function summary_() {
  const now = new Date();
  const sh = salesSheet_(now);
  const todayKey = Utilities.formatDate(now, TZ, 'yyyy-MM-dd');
  const monthKey = todayKey.slice(0, 7);
  const last = sh.getLastRow();
  const out = { ok: true, today: todayKey, todaySales: 0, todayItems: [], monthIn: 0, monthOut: 0, monthExp: 0, monthExpByCat: {} };
  if (last < 3) return finish_(out);

  const main = sh.getRange(3, 1, last - 2, 7).getValues();
  main.forEach(r => {
    const k = key_(r[0]); if (!k) return;
    const inc = num_(r[5]), exp = num_(r[6]);
    if (k.slice(0, 7) === monthKey) { out.monthIn += inc; out.monthOut += exp; }
    if (k === todayKey && inc > 0) { out.todaySales += inc; out.todayItems.push({ method: r[1], content: r[2], amount: inc }); }
  });

  const width = sh.getLastColumn();
  const hdr = sh.getRange(1, 1, 1, width).getValues()[0];
  const all = sh.getRange(3, 1, last - 2, width).getValues();
  EXPENSE_CATS.forEach(cat => {
    const c = hdr.indexOf(cat); if (c < 3) return;
    let s = 0;
    all.forEach(r => { const k = key_(r[c - 3]); if (k && k.slice(0, 7) === monthKey) s += num_(r[c]); });
    if (s) out.monthExpByCat[cat] = s;
    out.monthExp += s;
  });
  return finish_(out);
}
function finish_(o) { o.monthProfit = o.monthIn - o.monthOut - o.monthExp; return o; }

/* ---------- 共通の小道具 ---------- */
function salesSheet_(d) {
  const name = '令和' + (d.getFullYear() - 2018) + '年 売り上げ';
  const sh = ss_().getSheetByName(name);
  if (!sh) throw new Error('シート「' + name + '」が見つかりません');
  return sh;
}
// A列の最後の行の次に、A〜G を書く。H・I 列（利益・お客様名）は上の行の数式をそのまま引き継ぐ
function appendMainRow_(sh, vals) {
  const lastA = lastFilledRow_(sh, 1, 3);
  const row = lastA + 1;
  const src = Math.max(3, lastA);
  sh.getRange(src, 1, 1, 9).copyTo(sh.getRange(row, 1, 1, 9), SpreadsheetApp.CopyPasteType.PASTE_FORMAT, false);
  sh.getRange(row, 1, 1, 7).setValues([vals]);
  ['H', 'I'].forEach((L, i) => {
    const f = sh.getRange(src, 8 + i).getFormulaR1C1();
    if (f) sh.getRange(row, 8 + i).setFormulaR1C1(f);
    else if (i === 0) sh.getRange(row, 8).setValue(num_(vals[5]) - num_(vals[6]));
  });
  return row;
}
function lastFilledRow_(sh, col, startRow) {
  const n = sh.getLastRow() - startRow + 1;
  if (n < 1) return startRow - 1;
  const v = sh.getRange(startRow, col, n, 1).getValues();
  for (let i = v.length - 1; i >= 0; i--) if (v[i][0] !== '' && v[i][0] !== null) return startRow + i;
  return startRow - 1;
}
function firstEmptyRow_(sh, col, startRow) {
  const n = Math.max(1, sh.getLastRow() - startRow + 1);
  const v = sh.getRange(startRow, col, n, 1).getValues();
  for (let i = 0; i < v.length; i++) if (v[i][0] === '' || v[i][0] === null) return startRow + i;
  return startRow + v.length;
}
function headerCol_(sh, name) {
  const hdr = sh.getRange(1, 1, 1, sh.getLastColumn()).getValues()[0];
  const i = hdr.indexOf(name);
  return i < 0 ? 0 : i + 1;
}
function parseDate_(s) {
  if (!s) return null;
  const m = String(s).match(/^(\d{4})[-\/](\d{1,2})[-\/](\d{1,2})/);
  return m ? new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])) : null;
}
function key_(v) {
  if (v instanceof Date) return Utilities.formatDate(v, TZ, 'yyyy-MM-dd');
  const d = parseDate_(v);
  return d ? Utilities.formatDate(d, TZ, 'yyyy-MM-dd') : '';
}
function num_(v) {
  if (typeof v === 'number') return v;
  const n = Number(String(v || '').replace(/[¥,\s円]/g, ''));
  return isNaN(n) ? 0 : n;
}
function fmt_(d) { return Utilities.formatDate(d, TZ, 'yyyy/MM/dd'); }
function feeRate_(method) {
  const sh = ss_().getSheetByName('手数料');
  if (!sh || sh.getLastRow() < 2) return 0;
  const rows = sh.getRange(2, 1, sh.getLastRow() - 1, 2).getValues();
  const r = rows.find(x => String(x[0]).trim() === String(method));
  return r ? (Number(r[1]) || 0) / 100 : 0;
}
function auth_(t) {
  const tok = PropertiesService.getScriptProperties().getProperty('TOKEN');
  return !!tok && t === tok;
}
function json_(o) {
  return ContentService.createTextOutput(JSON.stringify(o)).setMimeType(ContentService.MimeType.JSON);
}


/* ---------- 領収書の発行記録（オーナー画面の「🧾 領収書を発行」から） ---------- */
function addReceipt_(b) {
  const ss = ss_();
  let sh = ss.getSheetByName('領収書発行記録');
  if (!sh) {
    sh = ss.insertSheet('領収書発行記録');
    sh.getRange(1, 1, 1, 10).setValues([['発行日時', '領収書No', '宛名', '金額', '但し書き', '支払い方法', '受け取った日', '区分', '発行した端末', 'メモ']]);
    sh.setFrozenRows(1);
    sh.getRange('A1:J1').setFontWeight('bold').setBackground('#e6f5ee');
    sh.setColumnWidth(3, 160); sh.setColumnWidth(5, 260); sh.setColumnWidth(10, 220);
  }
  const amount = Math.round(Number(b.amount));
  if (!amount || amount < 0) throw new Error('金額が不正です');
  const no = String(b.no || '');
  let n = 0;
  if (sh.getLastRow() > 1 && no) sh.getRange(2, 2, sh.getLastRow() - 1, 1).getValues().forEach(r => { if (String(r[0]) === no) n++; });
  const kind = n === 0 ? '初回発行' : '再発行（' + (n + 1) + '回目）';
  const d = parseDate_(b.date) || new Date();
  sh.appendRow([new Date(), no, String(b.to || ''), amount, String(b.forText || ''), String(b.method || ''), d, kind, String(b.device || ''), String(b.memo || '')]);
  sh.getRange(sh.getLastRow(), 4).setNumberFormat('¥#,##0');
  return { ok: true, kind: kind };
}
