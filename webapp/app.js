// Telegram Mini App логика на чистом Vanilla JS
const tg = window.Telegram?.WebApp;
if (tg) {
  try {
    tg.ready();
    tg.expand();
    if (tg.isVersionAtLeast && tg.isVersionAtLeast('6.1') && tg.setHeaderColor) {
      tg.setHeaderColor('bg_color');
    }
  } catch (e) {}
}

// Синхронизируем палитру Material с темой Telegram.
function syncMaterialTheme() {
  if (tg?.colorScheme) document.documentElement.dataset.theme = tg.colorScheme;
}
syncMaterialTheme();
if (tg?.onEvent) tg.onEvent('themeChanged', syncMaterialTheme);

// Персональные запросы идут через отдельный домен без общего кеша CDN.
const authBaseUrl = location.hostname === 'myrii.ru' ? 'https://auth.myrii.ru' : '';

const telegramUser = tg?.initDataUnsafe?.user || null;
const telegramUserId = telegramUser?.id || null;

function triggerHaptic(style = 'light') {
  if (tg?.HapticFeedback) {
    try {
      tg.HapticFeedback.impactOccurred(style);
    } catch (e) {}
  }
}

// Состояние приложения
const state = {
  currentGroupId: localStorage.getItem('selected_group_id') ? parseInt(localStorage.getItem('selected_group_id')) : null,
  currentGroupName: localStorage.getItem('selected_group_name') || '',
  currentWeek: 1,
  currentDay: 1,
  subgroup: localStorage.getItem('selected_subgroup') ? parseInt(localStorage.getItem('selected_subgroup')) : 0,
  scheduleData: null,
  allGroups: [],
  userChangedManually: false
};

// Элементы интерфейса
const el = {
  groupSelectBtn: document.getElementById('groupSelectBtn'),
  currentGroupName: document.getElementById('currentGroupName'),
  week1Btn: document.getElementById('week1Btn'),
  week2Btn: document.getElementById('week2Btn'),
  daysNav: document.getElementById('daysNav'),
  liveStatusBar: document.getElementById('liveStatusBar'),
  liveStatusText: document.getElementById('liveStatusText'),
  scheduleCards: document.getElementById('scheduleCards'),
  emptyState: document.getElementById('emptyState'),
  loadingState: document.getElementById('loadingState'),
  groupModal: document.getElementById('groupModal'),
  closeModalBtn: document.getElementById('closeModalBtn'),
  groupSearchInput: document.getElementById('groupSearchInput'),
  groupsListContainer: document.getElementById('groupsListContainer'),
  subgroupBtns: document.querySelectorAll('.sg-btn'),
  scheduleContainer: document.getElementById('scheduleContainer'),
  teacherModal: document.getElementById('teacherModal'),
  closeTeacherModalBtn: document.getElementById('closeTeacherModalBtn'),
  teacherLoading: document.getElementById('teacherLoading'),
  teacherContent: document.getElementById('teacherContent'),
  teacherPhoto: document.getElementById('teacherPhoto'),
  teacherAvatarFallback: document.getElementById('teacherAvatarFallback'),
  teacherFullName: document.getElementById('teacherFullName'),
  teacherPost: document.getElementById('teacherPost'),
  teacherDeptBadge: document.getElementById('teacherDeptBadge'),
  teacherRoom: document.getElementById('teacherRoom'),
  teacherRoomRow: document.getElementById('teacherRoomRow'),
  teacherDegree: document.getElementById('teacherDegree'),
  teacherDegreeRow: document.getElementById('teacherDegreeRow'),
  teacherPhone: document.getElementById('teacherPhone'),
  teacherPhoneRow: document.getElementById('teacherPhoneRow'),
  teacherEmail: document.getElementById('teacherEmail'),
  teacherEmailRow: document.getElementById('teacherEmailRow'),
  teacherDisciplines: document.getElementById('teacherDisciplines'),
  teacherDisciplinesRow: document.getElementById('teacherDisciplinesRow'),
  teacherSiteLink: document.getElementById('teacherSiteLink'),
  closeTeacherBottomBtn: document.getElementById('closeTeacherBottomBtn')
};

// Определение текущего времени и дня в Рубцовске (UTC+7)
function getRubtsovskDate() {
  const now = new Date();
  const utc = now.getTime() + now.getTimezoneOffset() * 60000;
  return new Date(utc + 7 * 3600000);
}

function parseParaTime(timeStr, defaultParaNum = 1) {
  const defaultTimes = {
    1: { s: 8 * 60 + 30, e: 10 * 60 + 0, sStr: "08:30", eStr: "10:00" },
    2: { s: 10 * 60 + 10, e: 11 * 60 + 40, sStr: "10:10", eStr: "11:40" },
    3: { s: 12 * 60 + 10, e: 13 * 60 + 40, sStr: "12:10", eStr: "13:40" },
    4: { s: 13 * 60 + 50, e: 15 * 60 + 20, sStr: "13:50", eStr: "15:20" },
    5: { s: 15 * 60 + 30, e: 17 * 60 + 0, sStr: "15:30", eStr: "17:00" },
    6: { s: 17 * 60 + 10, e: 18 * 60 + 40, sStr: "17:10", eStr: "18:40" }
  };

  if (!timeStr) return defaultTimes[defaultParaNum] || { s: 0, e: 0, sStr: "", eStr: "" };

  const cleaned = timeStr.replace(/<br\s*\/?>/gi, " - ").replace(/\./g, ":").trim();
  const match = cleaned.match(/(\d{1,2})[:.](\d{2})\s*-\s*(\d{1,2})[:.](\d{2})/);
  if (match) {
    const sH = parseInt(match[1]), sM = parseInt(match[2]);
    const eH = parseInt(match[3]), eM = parseInt(match[4]);
    return {
      s: sH * 60 + sM,
      e: eH * 60 + eM,
      sStr: `${String(sH).padStart(2, '0')}:${String(sM).padStart(2, '0')}`,
      eStr: `${String(eH).padStart(2, '0')}:${String(eM).padStart(2, '0')}`
    };
  }
  return defaultTimes[defaultParaNum] || { s: 0, e: 0, sStr: "", eStr: "" };
}

// Фоновая синхронизация настроек пользователя с ботом
async function syncUserWithBot(groupId, groupName, subgroup) {
  if (!tg?.initData) return;
  try {
    await fetch(`${authBaseUrl}/api/user/sync`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Telegram-Init-Data': tg.initData },
      body: JSON.stringify({
        group_id: groupId,
        group_name: groupName,
        subgroup: subgroup
      })
    });
  } catch (e) {
    console.warn('Синхронизация с ботом не удалась:', e);
  }
}

// Загрузка данных пользователя из бота
async function fetchUserBotSettings() {
  if (!tg?.initData) return null;
  try {
    const data = await fetchJson(`${authBaseUrl}/api/user`, {headers: {"X-Telegram-Init-Data":tg.initData}});
    if (data.group_id) return data;
  } catch (e) {
    console.warn('Не удалось загрузить настройки пользователя:', e);
  }
  return null;
}

// Сезонные и праздничные темы оформления иконок
const SEASON_THEMES = {
  new_year: { title: "С Новым Годом!", icon: "logo_app_zima.png" },
  student_day: { title: "День студента", icon: "logo_app_denisydenta.png" },
  defender_day: { title: "День защитника Отечества", icon: "logo_app_23fevrala.png" },
  women_day: { title: "Международный женский день", icon: "logo_app_8marta.png" },
  spring: { title: "Весна", icon: "logo_app_vesna.png" },
  victory_day: { title: "День Победы", icon: "logo_app_denpobed.png" },
  graduation: { title: "Выпускной и День молодежи", icon: "logo_app_vipsk.png" },
  summer: { title: "Лето", icon: "logo_app_leto.png" },
  city_day: { title: "День города Рубцовска", icon: "logo_app_dengoroda.png" },
  machinist_day: { title: "День машиностроителя (АТЗ)", icon: "logo_app_ATZ.png" },
  autumn: { title: "Золотая осень", icon: "logo_app_osen.png" },
  default: { title: "Классический РИИ", icon: "logo_app.png" }
};

function getActiveSeasonTheme(date = getRubtsovskDate()) {
  const m = date.getMonth() + 1; // 1-12
  const d = date.getDate();

  // 1. Точечные праздники
  if ((m === 12 && d >= 20) || (m === 1 && d <= 10)) return SEASON_THEMES.new_year;
  if (m === 1 && d === 25) return SEASON_THEMES.student_day;
  if (m === 2 && d >= 21 && d <= 24) return SEASON_THEMES.defender_day;
  if (m === 3 && d >= 7 && d <= 9) return SEASON_THEMES.women_day;
  if (m === 5 && d <= 10) return SEASON_THEMES.victory_day;
  if (m === 6 && d >= 20) return SEASON_THEMES.graduation;
  if (m === 9 && d >= 10 && d <= 20) return SEASON_THEMES.city_day;
  if (m === 9 && d >= 21 && d <= 30) return SEASON_THEMES.machinist_day;

  // 2. Сезоны
  if (m === 3 || m === 4 || m === 5) return SEASON_THEMES.spring;
  if (m === 6 || m === 7 || m === 8) return SEASON_THEMES.summer;
  if (m === 10 || m === 11) return SEASON_THEMES.autumn;

  return SEASON_THEMES.default;
}

function updateDynamicFavicon() {
  try {
    const theme = getActiveSeasonTheme();
    const iconUrl = `/icons/${theme.icon}`;
    const favUrl = `/icons/fav_${theme.icon}`;

    const link32 = document.querySelector("link[sizes='32x32']") || document.querySelector("link[rel='icon']");
    if (link32) link32.href = favUrl;

    const link512 = document.querySelector("link[sizes='512x512']");
    if (link512) link512.href = iconUrl;

    const linkShortcut = document.querySelector("link[rel='shortcut icon']");
    if (linkShortcut) linkShortcut.href = favUrl;

    const linkApple = document.querySelector("link[rel='apple-touch-icon']");
    if (linkApple) linkApple.href = iconUrl;

    const pwaIcon = document.querySelector(".pwa-icon");
    if (pwaIcon) pwaIcon.src = favUrl;
  } catch (e) {
    console.warn("Ошибка обновления динамического favicon:", e);
  }
}

let requestNumber = 0;
let dayStamp = getRubtsovskDate().toDateString();
const loadError = document.getElementById('loadError');
const offlineNotice = document.createElement('p');
offlineNotice.hidden = true;
el.scheduleCards.before(offlineNotice);

async function fetchJson(url, options = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 12000);
  try {
    const response = await fetch(url, {...options, signal:controller.signal});
    if (!response.ok) throw new Error('Ошибка загрузки');
    return await response.json();
  } finally {
    clearTimeout(timer);
  }
}

function showLoadError() {
  el.loadingState.classList.add('hidden');
  el.emptyState.classList.add('hidden');
  loadError.classList.remove('hidden');
}

document.getElementById('retrySchedule').onclick = () => {
  if (state.allGroups.length && state.currentGroupId) loadSchedule();
  else initApp();
};

// Загрузка списка групп и инициализация
async function initApp() {
  updateDynamicFavicon();
  try {
    loadError.classList.add('hidden');
    el.loadingState.classList.remove('hidden');
    state.allGroups = await fetchJson('/api/groups');
    if (!Array.isArray(state.allGroups) || !state.allGroups.length) {
      state.allGroups = [];
      throw new Error('Нет групп');
    }
    renderGroupsList();

    // 1. Проверяем настройки пользователя из Telegram-бота
    const botUser = await fetchUserBotSettings();
    const urlParams = new URLSearchParams(window.location.search);
    const paramGid = urlParams.get('group_id');

    if (botUser && botUser.group_id) {
      // Приоритет настроек из бота
      state.currentGroupId = botUser.group_id;
      state.currentGroupName = botUser.group_name;
      state.subgroup = botUser.subgroup ?? state.subgroup;
      localStorage.setItem('selected_group_id', state.currentGroupId);
      localStorage.setItem('selected_group_name', state.currentGroupName);
      localStorage.setItem('selected_subgroup', state.subgroup);
    } else if (paramGid) {
      const g = state.allGroups.find(x => x.id === parseInt(paramGid));
      if (g) {
        state.currentGroupId = g.id;
        state.currentGroupName = g.name;
        localStorage.setItem('selected_group_id', g.id);
        localStorage.setItem('selected_group_name', g.name);
      }
    }
    if (!state.currentGroupId && state.allGroups.length > 0) {
      // Если вообще ничего не выбрано
      state.currentGroupId = state.allGroups[0].id;
      state.currentGroupName = state.allGroups[0].name;
    }

    if (state.currentGroupId) {
      el.currentGroupName.textContent = state.currentGroupName;
      updateSubgroupButtonsUI();
      loadSchedule();
    }
  } catch (err) {
    showLoadError();
    console.error('Ошибка инициализации:', err);
  }
}

// Загрузка расписания
async function loadSchedule() {
  if (!state.currentGroupId) return;
  const request = ++requestNumber;
  const group = state.currentGroupId;
  state.scheduleData = null;
  loadError.classList.add('hidden');
  offlineNotice.hidden = true;
  window.dispatchEvent(new Event('push-group-changed'));

  document.getElementById('examSection').classList.add('hidden');
  document.getElementById('examSection').open = false;
  el.loadingState.classList.remove('hidden');
  el.emptyState.classList.add('hidden');
  el.scheduleCards.innerHTML = '';
  el.liveStatusBar.classList.add('hidden');

  try {
    const data = await fetchJson(`/api/schedule?group_id=${group}`);
    if (request !== requestNumber || state.currentGroupId !== group) return;
    if (!data?.scheduleData || typeof data.scheduleData !== 'object') throw new Error('Нет расписания');
    state.scheduleData = data;
    if (data.offlineAt) {
      offlineNotice.textContent = 'Офлайн · сохранено ' + new Date(data.offlineAt).toLocaleString('ru-RU');
      offlineNotice.hidden = false;
    }
    renderExams();

    const siteWeek = parseInt(state.scheduleData.weekNumber || 1);
    const rDate = getRubtsovskDate();
    let rDay = rDate.getDay();
    if (rDay === 0) rDay = 7;

    // Первичная установка текущей недели и дня
    if (!state.userChangedManually) {
      state.currentWeek = rDay === 7 ? 3 - siteWeek : siteWeek;
      state.currentDay = rDay > 6 ? 1 : rDay;
    }

    updateWeekButtonsUI();
    updateDaysNavUI();
    renderSchedule();
  } catch (err) {
    if (request !== requestNumber) return;
    state.scheduleData = null;
    showLoadError();
  }
}

function escapeAttr(str) {
  if (!str) return '';
  return String(str)
    .replace(/&/g, '&amp;')
    .replace(/'/g, '&#39;')
    .replace(/"/g, '&quot;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

function escapeHtml(str) {
  if (!str) return '';
  return String(str)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#039;');
}

function safeInstituteUrl(value) {
  if (!value) return null;
  try {
    const url = new URL(value, 'https://www.rubinst.ru/');
    if (url.protocol === 'https:' && ['www.rubinst.ru', 'rubinst.ru'].includes(url.hostname)
        && !url.username && !url.password && !url.port) return url.href;
  } catch (_) {}
  return null;
}

function renderTeacherHtml(teacher, post) {
  if (!teacher) return '';
  const cleanTeacher = teacher.trim();
  const cleanPost = (post || '').trim();
  const postDisplay = cleanPost ? ` (${cleanPost})` : '';
  return `<button type="button" class="teacher-btn-chip" data-teacher="${escapeAttr(cleanTeacher)}" data-post="${escapeAttr(cleanPost)}" title="Профиль преподавателя">
    <span class="material-symbols-rounded teacher-icon" aria-hidden="true">person</span>
    <span class="teacher-name">${escapeHtml(cleanTeacher)}</span>${postDisplay ? `<span class="teacher-post-hint">${escapeHtml(postDisplay)}</span>` : ''}
    <span class="material-symbols-rounded teacher-arrow" aria-hidden="true">chevron_right</span>
  </button>`;
}

// Отрисовка расписания на выбранный день
function renderSchedule() {
  if (!state.scheduleData) return;
  el.loadingState.classList.add('hidden');

  const weekData = state.scheduleData.scheduleData?.[String(state.currentWeek)] || {};
  const dayData = weekData[String(state.currentDay)] || {};
  const paraTimes = state.scheduleData.paraTimes || {};

  const rDate = getRubtsovskDate();
  let rDay = rDate.getDay();
  if (rDay === 0) rDay = 7;
  const siteWeek = parseInt(state.scheduleData.weekNumber || 1);
  const isToday = (state.currentWeek === siteWeek && state.currentDay === rDay);

  const curMins = rDate.getHours() * 60 + rDate.getMinutes();

  const sortedParas = Object.keys(dayData).filter(key => {
    const lesson = dayData[key];
    return lesson && (!lesson.isDouble || [1,2].some(i =>
      (!state.subgroup || state.subgroup === i) &&
      (lesson['subj'+i]?.trim() || String(lesson['aud'+i] ?? '').trim())));
  }).sort((a, b) => parseInt(a) - parseInt(b));

  if (sortedParas.length === 0) {
    el.scheduleCards.innerHTML = '';
    el.emptyState.classList.remove('hidden');
    el.liveStatusBar.classList.add('hidden');
    return;
  }

  el.emptyState.classList.add('hidden');

  // Расчет плашки живого статуса для сегодняшнего дня
  if (isToday) {
    let ongoingPara = null;
    let nextPara = null;

    for (const pStr of sortedParas) {
      const pN = parseInt(pStr);
      const tInfo = parseParaTime(paraTimes[pStr], pN);
      if (tInfo.s <= curMins && curMins < tInfo.e) {
        ongoingPara = { pN, rem: tInfo.e - curMins, eStr: tInfo.eStr };
        break;
      } else if (curMins < tInfo.s && !nextPara) {
        nextPara = { pN, rem: tInfo.s - curMins, sStr: tInfo.sStr };
      }
    }

    if (ongoingPara) {
      el.liveStatusText.textContent = `Идет ${ongoingPara.pN} пара (до ${ongoingPara.eStr}, осталось ${ongoingPara.rem} мин)`;
      el.liveStatusBar.classList.remove('hidden');
    } else if (nextPara) {
      const firstPN = parseInt(sortedParas[0]);
      const firstTInfo = parseParaTime(paraTimes[String(firstPN)], firstPN);
      if (curMins < firstTInfo.s) {
        el.liveStatusText.textContent = `Занятия не начались. ${firstPN} пара начнется в ${firstTInfo.sStr} (через ${firstTInfo.s - curMins} мин)`;
      } else {
        el.liveStatusText.textContent = `Перемена (до ${nextPara.sStr}, осталось ${nextPara.rem} мин). Следующая: ${nextPara.pN} пара`;
      }
      el.liveStatusBar.classList.remove('hidden');
    } else {
      el.liveStatusText.textContent = 'Все пары на сегодня завершены';
      el.liveStatusBar.classList.remove('hidden');
    }
  } else {
    el.liveStatusBar.classList.add('hidden');
  }

  // Генерация карточек пар
  let html = '';
  let foundNext = false;

  for (const pStr of sortedParas) {
    const item = dayData[pStr];
    const pN = parseInt(pStr);
    const tInfo = parseParaTime(paraTimes[pStr], pN);
    const timeDisplay = tInfo.sStr ? `${tInfo.sStr} - ${tInfo.eStr}` : '';

    let statusClass = '';
    let badgeHtml = '';

    if (isToday) {
      if (curMins >= tInfo.e) {
        statusClass = '';
        badgeHtml = '<span class="para-badge badge-completed">Завершена</span>';
      } else if (tInfo.s <= curMins && curMins < tInfo.e) {
        statusClass = 'is-ongoing';
        badgeHtml = '<span class="para-badge badge-ongoing">Идет сейчас</span>';
      } else if (curMins < tInfo.s && !foundNext) {
        statusClass = 'is-next';
        badgeHtml = '<span class="para-badge badge-next">Следующая</span>';
        foundNext = true;
      }
    }

    if (item.isDouble) {
      let partsHtml = '';
      if ((state.subgroup === 0 || state.subgroup === 1) && (item.subj1 || item.aud1)) {
        partsHtml += `
          <div class="subgroup-block">
            <div class="subgroup-label">1 подгруппа</div>
            <div class="para-subject">${escapeHtml(item.subj1 || 'Предмет')} <span class="type-pill">${item.type1 ? `(${escapeHtml(item.type1)})` : ''}</span></div>
            <div class="para-meta">
              ${item.aud1 ? `<span class="aud-pill">ауд. ${escapeHtml(item.aud1)}</span>` : ''}
              ${renderTeacherHtml(item.teacher1, item.teachPost1)}
            </div>
          </div>`;
      }
      if ((state.subgroup === 0 || state.subgroup === 2) && (item.subj2 || item.aud2)) {
        partsHtml += `
          <div class="subgroup-block">
            <div class="subgroup-label">2 подгруппа</div>
            <div class="para-subject">${escapeHtml(item.subj2 || 'Предмет')} <span class="type-pill">${item.type2 ? `(${escapeHtml(item.type2)})` : ''}</span></div>
            <div class="para-meta">
              ${item.aud2 ? `<span class="aud-pill">ауд. ${escapeHtml(item.aud2)}</span>` : ''}
              ${renderTeacherHtml(item.teacher2, item.teachPost2)}
            </div>
          </div>`;
      }

      html += `
        <div class="para-card ${statusClass}">
          <div class="para-header">
            <div class="para-num-time">
              <span class="para-num">${pN} пара</span>
              <span>${timeDisplay}</span>
            </div>
            ${badgeHtml}
          </div>
          ${partsHtml}
        </div>`;
    } else {
      html += `
        <div class="para-card ${statusClass}">
          <div class="para-header">
            <div class="para-num-time">
              <span class="para-num">${pN} пара</span>
              <span>${timeDisplay}</span>
            </div>
            ${badgeHtml}
          </div>
          <div class="para-subject">${escapeHtml(item.subj1 || 'Предмет')} <span class="type-pill">${item.type1 ? `(${escapeHtml(item.type1)})` : ''}</span></div>
          <div class="para-meta">
            ${item.aud1 ? `<span class="aud-pill">ауд. ${escapeHtml(item.aud1)}</span>` : ''}
            ${renderTeacherHtml(item.teacher1, item.teachPost1)}
          </div>
        </div>`;
    }
  }

  el.scheduleCards.innerHTML = html;
}

// Переключение недели
function setWeek(weekNum) {
  if (state.currentWeek === weekNum) return;
  triggerHaptic();
  state.userChangedManually = true;
  state.currentWeek = weekNum;
  updateWeekButtonsUI();
  renderSchedule();
}

// Переключение дня
function setDay(dayNum) {
  if (state.currentDay === dayNum) return;
  triggerHaptic();
  state.userChangedManually = true;
  state.currentDay = dayNum;
  updateDaysNavUI();
  renderSchedule();
}

// Выбор группы
function selectGroup(groupId, groupName) {
  triggerHaptic('medium');
  state.currentGroupId = groupId;
  state.currentGroupName = groupName;
  localStorage.setItem('selected_group_id', groupId);
  localStorage.setItem('selected_group_name', groupName);
  el.currentGroupName.textContent = groupName;
  closeGroupModal();
  syncUserWithBot(groupId, groupName, state.subgroup);
  loadSchedule();
}

function updateWeekButtonsUI() {
  el.week1Btn.classList.toggle('active', state.currentWeek === 1);
  el.week2Btn.classList.toggle('active', state.currentWeek === 2);
  moveSelectionIndicator(el.week1Btn.parentElement);
}

function updateDaysNavUI() {
  const rDate = getRubtsovskDate();
  let rDay = rDate.getDay();
  if (rDay === 0) rDay = 7;

  document.querySelectorAll('.day-chip').forEach(btn => {
    const d = parseInt(btn.dataset.day);
    btn.classList.toggle('active', d === state.currentDay);
    btn.classList.toggle('today-badge', d === rDay);
  });
}

function updateSubgroupButtonsUI() {
  el.subgroupBtns.forEach(b => {
    b.classList.toggle('active', parseInt(b.dataset.sg) === state.subgroup);
  });
  moveSelectionIndicator(el.subgroupBtns[0].parentElement);
}

// Отрисовка списка групп в модалке
function renderGroupsList(filterQuery = '') {
  const query = filterQuery.toLowerCase().trim().replace(/[\s\-_]/g, '');
  const courses = {};

  state.allGroups.forEach(g => {
    const gNorm = g.name.toLowerCase().replace(/[\s\-_]/g, '');
    if (!query || gNorm.includes(query)) {
      courses[g.course] = courses[g.course] || [];
      courses[g.course].push(g);
    }
  });

  const fragment = document.createDocumentFragment();
  for (const course of Object.keys(courses).sort((a, b) => Number(a) - Number(b))) {
    const title = document.createElement('div');
    title.className = 'course-section-title';
    title.textContent = `${course} курс`;
    fragment.append(title);
    for (const group of courses[course]) {
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'group-item-btn';
      button.textContent = group.name;
      button.addEventListener('click', () => selectGroup(group.id, group.name));
      fragment.append(button);
    }
  }
  if (!fragment.childNodes.length) {
    const message = document.createElement('p');
    message.style.cssText = 'text-align:center; padding:20px; color:var(--hint-color)';
    message.textContent = 'Группы не найдены';
    fragment.append(message);
  }
  el.groupsListContainer.replaceChildren(fragment);
}

// Модалка групп
function openGroupModal() {
  triggerHaptic();
  el.groupModal.classList.remove('hidden');
  el.groupSearchInput.value = '';
  renderGroupsList();
  el.groupSearchInput.focus();
}

function closeGroupModal() {
  el.groupModal.classList.add('hidden');
}

const teacherCache = new Map();

// Модальное окно преподавателя с кэшированием
async function openTeacherModal(name, post) {
  if (!name) return;
  triggerHaptic();
  el.teacherModal.classList.remove('hidden');

  const cacheKey = `${name.trim()}|${(post || '').trim()}`;
  if (teacherCache.has(cacheKey)) {
    populateTeacherModal(teacherCache.get(cacheKey));
    el.teacherLoading.classList.add('hidden');
    el.teacherContent.classList.remove('hidden');
    return;
  }

  el.teacherLoading.classList.remove('hidden');
  el.teacherContent.classList.add('hidden');

  try {
    const res = await fetch(`/api/teacher?name=${encodeURIComponent(name)}&post=${encodeURIComponent(post || '')}`);
    if (!res.ok) throw new Error('Ошибка загрузки данных');
    const data = await res.json();
    teacherCache.set(cacheKey, data);
    populateTeacherModal(data);
  } catch (e) {
    console.error('Ошибка получения данных преподавателя:', e);
    populateTeacherModal({
      full_name: name,
      post: post || 'Преподаватель',
      profile_url: 'https://www.rubinst.ru/structure'
    });
  } finally {
    el.teacherLoading.classList.add('hidden');
    el.teacherContent.classList.remove('hidden');
  }
}

function populateTeacherModal(t) {
  el.teacherFullName.textContent = t.full_name || 'Преподаватель';
  el.teacherPost.textContent = t.post || '';

  if (t.department) {
    el.teacherDeptBadge.textContent = t.department;
    el.teacherDeptBadge.classList.remove('hidden');
  } else {
    el.teacherDeptBadge.classList.add('hidden');
  }

  // Фотография
  const photoUrl = safeInstituteUrl(t.photo_url);
  if (photoUrl) {
    el.teacherPhoto.src = photoUrl;
    el.teacherPhoto.classList.remove('hidden');
    el.teacherAvatarFallback.classList.add('hidden');
    el.teacherPhoto.onerror = () => {
      el.teacherPhoto.classList.add('hidden');
      el.teacherAvatarFallback.classList.remove('hidden');
    };
  } else {
    el.teacherPhoto.classList.add('hidden');
    el.teacherAvatarFallback.classList.remove('hidden');
  }

  // Аудитория
  if (t.room) {
    el.teacherRoom.textContent = t.room;
    el.teacherRoomRow.classList.remove('hidden');
  } else {
    el.teacherRoomRow.classList.add('hidden');
  }

  // Степень / Звание
  const degreeParts = [t.degree, t.title].filter(Boolean);
  if (degreeParts.length > 0) {
    el.teacherDegree.textContent = degreeParts.join(', ');
    el.teacherDegreeRow.classList.remove('hidden');
  } else {
    el.teacherDegreeRow.classList.add('hidden');
  }

  // Телефон
  if (t.phones && t.phones.length > 0) {
    el.teacherPhone.innerHTML = t.phones
      .map(p => `<a class="info-link" href="tel:${escapeAttr(p.dial)}">${escapeHtml(p.display)}</a>`)
      .join(', ');
    el.teacherPhoneRow.classList.remove('hidden');
  } else if (t.phone) {
    const rawDigits = t.phone.replace(/[^0-9]/g, '');
    let dial = '';
    if (rawDigits.length === 5) {
      dial = `+738557${rawDigits}`;
    } else if (rawDigits.startsWith('738557') || rawDigits.startsWith('838557')) {
      dial = `+738557${rawDigits.slice(-5)}`;
    } else if (rawDigits.length === 10 && rawDigits.startsWith('38557')) {
      dial = `+738557${rawDigits.slice(5)}`;
    } else if (rawDigits.startsWith('8')) {
      dial = `+7${rawDigits.slice(1)}`;
    } else {
      dial = rawDigits ? `+${rawDigits}` : '';
    }
    el.teacherPhone.innerHTML = `<a class="info-link" href="tel:${dial}">${escapeHtml(t.phone)}</a>`;
    el.teacherPhoneRow.classList.remove('hidden');
  } else {
    el.teacherPhoneRow.classList.add('hidden');
  }

  // Email
  if (t.email) {
    const emails = t.email.split(/\s+/).filter(Boolean);
    el.teacherEmail.innerHTML = emails.map(m => `<a class="info-link" href="mailto:${escapeAttr(m)}">${escapeHtml(m)}</a>`).join(', ');
    el.teacherEmailRow.classList.remove('hidden');
  } else {
    el.teacherEmailRow.classList.add('hidden');
  }

  // Дисциплины
  if (t.disciplines) {
    el.teacherDisciplines.textContent = t.disciplines;
    el.teacherDisciplinesRow.classList.remove('hidden');
  } else {
    el.teacherDisciplinesRow.classList.add('hidden');
  }

  // Ссылка на сайт РИИ
  el.teacherSiteLink.href = safeInstituteUrl(t.profile_url) || 'https://www.rubinst.ru/structure';
}

function closeTeacherModal() {
  el.teacherModal.classList.add('hidden');
}

// Свайпы дней недели (Touch gestures)
let touchStartX = 0;
let touchStartY = 0;

el.scheduleContainer.addEventListener('touchstart', e => {
  touchStartX = e.changedTouches[0].screenX;
  touchStartY = e.changedTouches[0].screenY;
}, { passive: true });

el.scheduleContainer.addEventListener('touchend', e => {
  const diffX = e.changedTouches[0].screenX - touchStartX;
  const diffY = e.changedTouches[0].screenY - touchStartY;

  if (Math.abs(diffX) > Math.abs(diffY) && Math.abs(diffX) > 50) {
    if (diffX < 0) {
      if (state.currentDay < 6) {
        setDay(state.currentDay + 1);
      } else if (state.currentDay === 6) {
        state.currentWeek = state.currentWeek === 1 ? 2 : 1;
        setDay(1);
      }
    } else {
      if (state.currentDay > 1) {
        setDay(state.currentDay - 1);
      } else if (state.currentDay === 1) {
        state.currentWeek = state.currentWeek === 1 ? 2 : 1;
        setDay(6);
      }
    }
  }
}, { passive: true });

// Обработчики событий
el.groupSelectBtn.addEventListener('click', openGroupModal);
el.closeModalBtn.addEventListener('click', closeGroupModal);
el.groupModal.addEventListener('click', e => {
  if (e.target === el.groupModal) closeGroupModal();
});

el.closeTeacherModalBtn.addEventListener('click', closeTeacherModal);
el.closeTeacherBottomBtn?.addEventListener('click', closeTeacherModal);
el.teacherModal.addEventListener('click', e => {
  if (e.target === el.teacherModal) closeTeacherModal();
});

// Делегирование кликов по кнопкам преподавателя в карточках расписания
el.scheduleCards.addEventListener('click', e => {
  const btn = e.target.closest('.teacher-btn-chip');
  if (btn) {
    e.preventDefault();
    e.stopPropagation();
    const teacher = btn.dataset.teacher;
    const post = btn.dataset.post || '';
    if (teacher) {
      openTeacherModal(teacher, post);
    }
  }
});

document.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    closeGroupModal();
    closeTeacherModal();
  }
});

el.groupSearchInput.addEventListener('input', e => {
  renderGroupsList(e.target.value);
});

el.week1Btn.addEventListener('click', () => setWeek(1));
el.week2Btn.addEventListener('click', () => setWeek(2));

el.daysNav.addEventListener('click', e => {
  const btn = e.target.closest('.day-chip');
  if (btn) setDay(parseInt(btn.dataset.day));
});

el.subgroupBtns.forEach(btn => {
  btn.addEventListener('click', () => {
    triggerHaptic();
    state.subgroup = parseInt(btn.dataset.sg);
    localStorage.setItem('selected_subgroup', state.subgroup);
    updateSubgroupButtonsUI();
    syncUserWithBot(state.currentGroupId, state.currentGroupName, state.subgroup);
    renderSchedule();
  });
});

// Регистрация Service Worker для PWA и офлайн-режима
if ('serviceWorker' in navigator) {
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('/sw.js', { updateViaCache: 'none' }).catch(err => {
      console.warn('SW registration failed:', err);
    });
  });
}

// Установка PWA в браузере вне Telegram
let deferredPrompt = null;
const pwaBanner = document.getElementById('pwaInstallBanner');
const pwaBtn = document.getElementById('pwaInstallBtn');

window.addEventListener('beforeinstallprompt', (e) => {
  e.preventDefault();
  deferredPrompt = e;
  // Показываем только в браузере, если открыто не внутри Telegram WebApp
  if (!tg?.initData) {
    pwaBanner?.classList.remove('hidden');
  }
});

pwaBtn?.addEventListener('click', async () => {
  if (deferredPrompt) {
    deferredPrompt.prompt();
    const { outcome } = await deferredPrompt.userChoice;
    if (outcome === 'accepted') {
      pwaBanner?.classList.add('hidden');
    }
    deferredPrompt = null;
  }
});

window.addEventListener('appinstalled', () => {
  pwaBanner?.classList.add('hidden');
  deferredPrompt = null;
});

// Запуск приложения
setupSlidingIndicators();
updateSubgroupButtonsUI();
function updateClock() {
  if (document.hidden) return;
  const today = getRubtsovskDate().toDateString();
  if (today !== dayStamp) {
    dayStamp = today;
    state.userChangedManually = false;
    loadSchedule();
  } else if (state.scheduleData) {
    renderSchedule();
  }
}
setInterval(updateClock, 30000);
document.addEventListener('visibilitychange', updateClock);
window.addEventListener('online', () => {
  if (!state.allGroups.length) initApp();
  else if (state.scheduleData?.offlineAt || !loadError.classList.contains('hidden')) loadSchedule();
});
initApp();

// Сессия не зависит от выбранной недели и подгруппы.
function renderExams() {
  const section = document.getElementById('examSection');
  const list = document.getElementById('examList');
  list.replaceChildren();
  const exams = Array.isArray(state.scheduleData?.exams) ? state.scheduleData.exams : [];
  const key = exam => {
    const parts = String(exam.date || '').split('.');
    return `${parts[2]?.padStart(4, '20') || ''}-${parts[1] || ''}-${parts[0] || ''} ${String(exam.time || '').padStart(5, '0')}`;
  };
  section.classList.toggle('hidden', exams.length === 0);
  document.getElementById('examCount').textContent = `· ${exams.length}`;
  for (const exam of [...exams].sort((a, b) => key(a).localeCompare(key(b)))) {
    const card = document.createElement('article');
    card.className = 'exam-card';
    const meta = document.createElement('p');
    meta.className = 'exam-meta';
    meta.textContent = `${exam.date || 'Дата уточняется'} · ${exam.time || 'Время уточняется'}`;
    const title = document.createElement('h3');
    title.textContent = exam.subj || 'Предмет уточняется';
    const info = document.createElement('p');
    info.textContent = [exam.type, exam.aud ? `ауд. ${exam.aud}` : 'Аудитория уточняется'].filter(Boolean).join(' · ');
    card.append(meta, title, info);
    list.append(card);
  }
}
