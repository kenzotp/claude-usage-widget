'use strict';
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('widget', {
  onLines: (cb) => ipcRenderer.on('lines', (_e, l) => cb(l)),
  dragStart: (p) => ipcRenderer.send('drag-start', p),
  dragMove: (p) => ipcRenderer.send('drag-move', p),
  dragEnd: () => ipcRenderer.send('drag-end'),
  resize: (s) => ipcRenderer.send('resize', s),
  contextMenu: () => ipcRenderer.send('context-menu'),
});
