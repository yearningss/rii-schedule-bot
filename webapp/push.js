// Разрешение запрашивается только после нажатия кнопки пользователем.
(async () => {
  const telegramLaunch = new URLSearchParams(location.hash.slice(1));
  if (window.Telegram?.WebApp?.initData || telegramLaunch.has('tgWebAppPlatform') || telegramLaunch.has('tgWebAppData')) return;

  const button = document.getElementById('pushSubscribeBtn');
  if (!button || !('Notification' in window) || !('serviceWorker' in navigator) || !('PushManager' in window)) return;
  const status = document.getElementById('pushStatus');
  const key = name => {
    let value = localStorage.getItem(name);
    if (!value) {
      value = Array.from(crypto.getRandomValues(new Uint8Array(32)), x => x.toString(16).padStart(2, '0')).join('');
      localStorage.setItem(name, value);
    }
    return value;
  };
  const save = async token => {
    const response = await fetch('/api/push/subscription', {
      method: 'POST', headers: {'Content-Type': 'application/json'},
      body: JSON.stringify({installation:key('push_installation'), secret:key('push_secret'), token, platform:'web', group_id: state.currentGroupId || null})
    });
    if (!response.ok) throw new Error('Не удалось сохранить подписку. Попробуйте позже.');
  };
  try {
    const response = await fetch('/api/push/config');
    if (!response.ok) return;
    const config = await response.json();
    if (!config.web?.appId || !config.vapidKey) return;
    const app = await import('https://www.gstatic.com/firebasejs/11.10.0/firebase-app.js');
    const fcm = await import('https://www.gstatic.com/firebasejs/11.10.0/firebase-messaging.js');
    if (!await fcm.isSupported()) return;
    const messaging = fcm.getMessaging(app.initializeApp(config.web));
    const registration = await navigator.serviceWorker.register('/firebase-messaging-sw.js', {scope:'/push-notifications/'});
    const token = () => fcm.getToken(messaging, {vapidKey:config.vapidKey, serviceWorkerRegistration:registration});
    const updateLabel = () => {
      const enabled = localStorage.getItem('push_announcements') === 'true';
      button.setAttribute('aria-pressed', String(enabled));
      button.title = enabled ? 'Отключить объявления' : 'Включить объявления';
    };
    updateLabel();
    button.classList.remove('hidden');
    const syncGroup = async () => {
      if (button.disabled || Notification.permission !== 'granted' ||
          localStorage.getItem('push_announcements') !== 'true') return;
      try {
        const value = await token();
        if (value && !button.disabled && localStorage.getItem('push_announcements') === 'true') await save(value);
      } catch (_) { /* Повторяем при следующем открытии расписания. */ }
    };
    window.addEventListener('push-group-changed', syncGroup);
    await syncGroup();
    button.addEventListener('click', async () => {
      button.disabled = true;
      status.textContent = '';
      try {
        if (localStorage.getItem('push_announcements') === 'true') {
          await save(null);
          localStorage.setItem('push_announcements', 'false');
          try { await fcm.deleteToken(messaging); } catch (_) {}
        } else {
          if (await Notification.requestPermission() !== 'granted') throw new Error('Разрешите уведомления в настройках браузера.');
          const value = await token();
          if (!value) throw new Error('Не удалось зарегистрировать браузер.');
          await save(value);
          localStorage.setItem('push_announcements', 'true');
        }
        updateLabel();
      } catch (error) {status.textContent = error.message || 'Не удалось изменить подписку';}
      finally {button.disabled = false;}
    });
    fcm.onMessage(messaging, message => {
      if (localStorage.getItem('push_announcements') === 'true' && message.notification) {
        registration.showNotification(message.notification.title || 'РИИ Расписание', {
          body: message.notification.body || '', icon:'/favicon.png', data:{url:'https://myrii.ru/'}
        });
      }
    });
  } catch (_) { /* Ошибка push не мешает загрузке расписания. */ }
})();
