// Работает отдельно от офлайн-кэша расписания.
self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil(clients.openWindow('https://myrii.ru/'));
});
importScripts('https://www.gstatic.com/firebasejs/11.10.0/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/11.10.0/firebase-messaging-compat.js');
importScripts('/api/push/worker-config.js');
if (self.riiFirebaseConfig?.appId) {
  firebase.initializeApp(self.riiFirebaseConfig);
  firebase.messaging();
}
