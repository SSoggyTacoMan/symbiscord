// Native PATCH/DELETE requests in flight (DirectBackend.qml): id -> { cb, guard }.
// A library so the table is one shared JS object (a QML 1.1 `variant` would be a copy).
.pragma library

var calls = {};
var uploads = {};   // Client.qml: relay-mode photo uploads by native id
