#import "PythonEmbed.h"

#include <Python.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool g_python_ready = false;
static thread_local char g_last_error[4096];

static void set_last_error(const char *message) {
  if (message == nullptr) {
    g_last_error[0] = '\0';
    return;
  }
  strncpy(g_last_error, message, sizeof(g_last_error) - 1);
  g_last_error[sizeof(g_last_error) - 1] = '\0';
}

const char *tunebag_python_last_error(void) { return g_last_error; }

void tunebag_python_free_string(char *value) {
  if (value != nullptr) {
    free(value);
  }
}

static char *dup_utf8(PyObject *obj) {
  if (obj == nullptr) {
    return nullptr;
  }
  const char *utf8 = PyUnicode_AsUTF8(obj);
  if (utf8 == nullptr) {
    return nullptr;
  }
  return strdup(utf8);
}

static char *format_python_exception(void) {
  PyObject *type = nullptr;
  PyObject *value = nullptr;
  PyObject *traceback = nullptr;
  PyErr_Fetch(&type, &value, &traceback);
  if (type == nullptr) {
    return strdup("Python exception (no error set)");
  }
  PyErr_NormalizeException(&type, &value, &traceback);
  if (traceback != nullptr && value != nullptr) {
    PyException_SetTraceback(value, traceback);
  }

  char *fallback = nullptr;
  if (value != nullptr) {
    PyObject *str_value = PyObject_Str(value);
    if (str_value != nullptr) {
      const char *utf8 = PyUnicode_AsUTF8(str_value);
      if (utf8 != nullptr) {
        PyObject *type_name = type != nullptr ? PyObject_GetAttrString(type, "__name__") : nullptr;
        const char *name = type_name != nullptr ? PyUnicode_AsUTF8(type_name) : "Exception";
        char buf[2048];
        snprintf(buf, sizeof(buf), "%s: %s", name != nullptr ? name : "Exception", utf8);
        fallback = strdup(buf);
        Py_XDECREF(type_name);
      }
      Py_DECREF(str_value);
    }
  }

  PyObject *module = PyImport_ImportModule("traceback");
  if (module == nullptr) {
    PyErr_Clear();
    Py_XDECREF(type);
    Py_XDECREF(value);
    Py_XDECREF(traceback);
    return fallback != nullptr ? fallback : strdup("Python exception (traceback import failed)");
  }
  PyObject *formatter = PyObject_GetAttrString(module, "format_exception");
  Py_DECREF(module);
  if (formatter == nullptr) {
    PyErr_Clear();
    Py_XDECREF(type);
    Py_XDECREF(value);
    Py_XDECREF(traceback);
    return fallback != nullptr ? fallback
                               : strdup("Python exception (traceback.format_exception missing)");
  }

  PyObject *tb_arg = traceback != nullptr ? traceback : Py_None;
  PyObject *formatted =
      PyObject_CallFunctionObjArgs(formatter, type, value != nullptr ? value : Py_None, tb_arg, nullptr);
  Py_DECREF(formatter);
  Py_XDECREF(type);
  Py_XDECREF(value);
  Py_XDECREF(traceback);

  if (formatted == nullptr) {
    PyErr_Clear();
    return fallback != nullptr ? fallback : strdup("Python exception (format failed)");
  }

  PyObject *sep = PyUnicode_FromString("");
  PyObject *joined = sep != nullptr ? PyUnicode_Join(sep, formatted) : nullptr;
  Py_XDECREF(sep);
  Py_DECREF(formatted);
  char *out = dup_utf8(joined);
  Py_XDECREF(joined);
  if (out != nullptr) {
    free(fallback);
    return out;
  }
  return fallback != nullptr ? fallback : strdup("Python exception (format encode failed)");
}

static char *json_dumps_pyobject(PyObject *value) {
  PyObject *json_mod = PyImport_ImportModule("json");
  if (json_mod == nullptr) {
    return nullptr;
  }
  PyObject *dumps = PyObject_GetAttrString(json_mod, "dumps");
  Py_DECREF(json_mod);
  if (dumps == nullptr) {
    return nullptr;
  }
  PyObject *dumped = PyObject_CallFunctionObjArgs(dumps, value, nullptr);
  Py_DECREF(dumps);
  if (dumped == nullptr) {
    return nullptr;
  }
  char *out = dup_utf8(dumped);
  Py_DECREF(dumped);
  return out;
}

static void prepend_sys_path(const char *path) {
  if (path == nullptr || path[0] == '\0') {
    return;
  }
  PyObject *sys_path = PySys_GetObject("path");  // borrowed
  if (sys_path == nullptr || !PyList_Check(sys_path)) {
    return;
  }
  PyObject *entry = PyUnicode_DecodeFSDefault(path);
  if (entry == nullptr) {
    PyErr_Clear();
    return;
  }
  if (PyList_Insert(sys_path, 0, entry) != 0) {
    PyErr_Clear();
  }
  Py_DECREF(entry);
}

static void apply_python_path_env(void) {
  const char *src = getenv("TUNEBAG_SRC");
  if (src != nullptr && src[0] != '\0') {
    prepend_sys_path(src);
  }

  const char *pythonpath = getenv("PYTHONPATH");
  if (pythonpath == nullptr || pythonpath[0] == '\0') {
    return;
  }
  char *copy = strdup(pythonpath);
  if (copy == nullptr) {
    return;
  }
  // Prepend in reverse so the first PYTHONPATH entry ends up first.
  char *segments[64];
  size_t count = 0;
  for (char *tok = strtok(copy, ":"); tok != nullptr && count < 64;
       tok = strtok(nullptr, ":")) {
    segments[count++] = tok;
  }
  for (size_t i = count; i > 0; --i) {
    prepend_sys_path(segments[i - 1]);
  }
  free(copy);
}

static bool configure_python_home(void) {
  const char *home = getenv("PYTHONHOME");
  if (home == nullptr || home[0] == '\0') {
    return true;
  }

  PyStatus status;
  PyConfig config;
  PyConfig_InitPythonConfig(&config);

  status = PyConfig_Read(&config);
  if (PyStatus_Exception(status)) {
    set_last_error("PyConfig_Read failed");
    PyConfig_Clear(&config);
    return false;
  }

  wchar_t *whome = Py_DecodeLocale(home, nullptr);
  if (whome == nullptr) {
    set_last_error("Failed to decode PYTHONHOME");
    PyConfig_Clear(&config);
    return false;
  }
  status = PyConfig_SetString(&config, &config.home, whome);
  PyMem_RawFree(whome);
  if (PyStatus_Exception(status)) {
    set_last_error("PyConfig_SetString(home) failed");
    PyConfig_Clear(&config);
    return false;
  }

  status = Py_InitializeFromConfig(&config);
  PyConfig_Clear(&config);
  if (PyStatus_Exception(status)) {
    set_last_error("Py_InitializeFromConfig failed");
    return false;
  }
  return true;
}

bool tunebag_python_ensure_initialized(void) {
  if (g_python_ready) {
    return true;
  }
  set_last_error(nullptr);

  wchar_t program[256];
  wcscpy(program, L"tunebag_shell");
  Py_SetProgramName(program);

  const char *home = getenv("PYTHONHOME");
  if (home != nullptr && home[0] != '\0') {
    if (!configure_python_home()) {
      return false;
    }
  } else {
    Py_Initialize();
  }

  if (!Py_IsInitialized()) {
    set_last_error("Py_Initialize did not initialize Python");
    return false;
  }

  apply_python_path_env();
  // Py_Initialize leaves this thread holding the GIL. Release it before any
  // other thread (hostQueue) calls PyGILState_Ensure — otherwise invoke hangs
  // forever in take_gil while no Python thread is runnable (empty Shell UI).
  (void)PyEval_SaveThread();
  g_python_ready = true;
  return true;
}

static PyObject *import_host_module(void) {
  return PyImport_ImportModule("tunebag.device_shell_host");
}

char *tunebag_python_bridge_start(const char *name, const char *data_dir, bool origin_fetch) {
  set_last_error(nullptr);
  if (!tunebag_python_ensure_initialized()) {
    return nullptr;
  }

  PyGILState_STATE gil = PyGILState_Ensure();
  char *payload = nullptr;

  PyObject *module = import_host_module();
  if (module == nullptr) {
    char *err = format_python_exception();
    set_last_error(err);
    tunebag_python_free_string(err);
    PyGILState_Release(gil);
    return nullptr;
  }

  PyObject *callable = PyObject_GetAttrString(module, "bridge_start");
  Py_DECREF(module);
  if (callable == nullptr) {
    char *err = format_python_exception();
    set_last_error(err);
    tunebag_python_free_string(err);
    PyGILState_Release(gil);
    return nullptr;
  }

  PyObject *args = PyTuple_Pack(1, PyUnicode_FromString(name));
  PyObject *kwargs = PyDict_New();
  if (data_dir != nullptr && data_dir[0] != '\0') {
    PyDict_SetItemString(kwargs, "data_dir", PyUnicode_FromString(data_dir));
  }
  // ADR-0013: a restricted SKU must stay origin-off on the Python escape hatch too.
  PyDict_SetItemString(kwargs, "origin_fetch", origin_fetch ? Py_True : Py_False);

  PyObject *result = PyObject_Call(callable, args, kwargs);
  Py_DECREF(callable);
  Py_DECREF(args);
  Py_DECREF(kwargs);

  if (result == nullptr) {
    char *err = format_python_exception();
    set_last_error(err);
    tunebag_python_free_string(err);
    PyGILState_Release(gil);
    return nullptr;
  }

  payload = json_dumps_pyobject(result);
  Py_DECREF(result);
  if (payload == nullptr) {
    char *err = format_python_exception();
    set_last_error(err != nullptr ? err : "json.dumps failed");
    tunebag_python_free_string(err);
  }
  PyGILState_Release(gil);
  return payload;
}

void tunebag_python_bridge_stop(void) {
  if (!g_python_ready) {
    return;
  }
  PyGILState_STATE gil = PyGILState_Ensure();
  PyObject *module = import_host_module();
  if (module != nullptr) {
    PyObject *callable = PyObject_GetAttrString(module, "bridge_stop");
    Py_DECREF(module);
    if (callable != nullptr) {
      PyObject_CallNoArgs(callable);
      Py_DECREF(callable);
    }
  }
  PyErr_Clear();
  PyGILState_Release(gil);
}

bool tunebag_python_bridge_ping(void) {
  if (!g_python_ready) {
    return false;
  }
  PyGILState_STATE gil = PyGILState_Ensure();
  bool alive = false;
  PyObject *module = import_host_module();
  if (module != nullptr) {
    PyObject *callable = PyObject_GetAttrString(module, "bridge_ping");
    Py_DECREF(module);
    if (callable != nullptr) {
      PyObject *result = PyObject_CallNoArgs(callable);
      Py_DECREF(callable);
      if (result != nullptr) {
        alive = PyObject_IsTrue(result) == 1;
        Py_DECREF(result);
      }
    }
  }
  PyErr_Clear();
  PyGILState_Release(gil);
  return alive;
}

char *tunebag_python_bridge_invoke_json(const char *method, const char *arguments_json) {
  set_last_error(nullptr);
  if (!tunebag_python_ensure_initialized()) {
    return nullptr;
  }

  PyGILState_STATE gil = PyGILState_Ensure();
  char *payload = nullptr;

  PyObject *module = import_host_module();
  if (module == nullptr) {
    char *err = format_python_exception();
    set_last_error(err);
    tunebag_python_free_string(err);
    PyGILState_Release(gil);
    return nullptr;
  }

  PyObject *callable = PyObject_GetAttrString(module, "bridge_invoke_json");
  Py_DECREF(module);
  if (callable == nullptr) {
    char *err = format_python_exception();
    set_last_error(err);
    tunebag_python_free_string(err);
    PyGILState_Release(gil);
    return nullptr;
  }

  const char *args_json = (arguments_json != nullptr) ? arguments_json : "{}";
  PyObject *result =
      PyObject_CallFunction(callable, "ss", method, args_json);
  Py_DECREF(callable);

  if (result == nullptr) {
    char *err = format_python_exception();
    set_last_error(err);
    tunebag_python_free_string(err);
    PyGILState_Release(gil);
    return nullptr;
  }

  payload = dup_utf8(result);
  Py_DECREF(result);
  PyGILState_Release(gil);
  return payload;
}


// --- Host→Dart notice push (ViewNoticeBus section ids) ----------------------

namespace {

struct NoticeSink {
  tunebag_python_notice_cb cb;
  void *ctx;
};

NoticeSink g_notice_sink = {nullptr, nullptr};
PyObject *g_notice_unsubscribe = nullptr;  // Python callable, owned
const char *const kNoticeSinkCapsule = "tunebag.notice_sink";

// Called by Python (``bridge_subscribe_notices``) on the mutating thread, GIL held.
// Copy + drop the GIL before the Swift/GCD hop so a fill worker cannot keep the
// GIL while hostQueue is waiting on PyGILState_Ensure (empty Shell UI).
PyObject *notice_trampoline(PyObject *self, PyObject *arg) {
  const char *utf8 = PyUnicode_Check(arg) ? PyUnicode_AsUTF8(arg) : nullptr;
  if (utf8 == nullptr) {
    PyErr_Clear();
    Py_RETURN_NONE;
  }
  auto *sink = static_cast<NoticeSink *>(PyCapsule_GetPointer(self, kNoticeSinkCapsule));
  if (sink != nullptr && sink->cb != nullptr) {
    char *copy = strdup(utf8);
    if (copy == nullptr) {
      PyErr_NoMemory();
      return nullptr;
    }
    Py_BEGIN_ALLOW_THREADS
    sink->cb(copy, sink->ctx);
    Py_END_ALLOW_THREADS
    free(copy);
  }
  Py_RETURN_NONE;
}

PyMethodDef g_notice_method_def = {"tunebag_notice", notice_trampoline, METH_O, nullptr};

void unsubscribe_notices_locked(void) {
  if (g_notice_unsubscribe != nullptr) {
    PyObject *result = PyObject_CallNoArgs(g_notice_unsubscribe);
    Py_XDECREF(result);
    PyErr_Clear();
    Py_DECREF(g_notice_unsubscribe);
    g_notice_unsubscribe = nullptr;
  }
  g_notice_sink.cb = nullptr;
  g_notice_sink.ctx = nullptr;
}

}  // namespace

void tunebag_python_bridge_unsubscribe_notices(void) {
  if (!g_python_ready) {
    return;
  }
  PyGILState_STATE gil = PyGILState_Ensure();
  unsubscribe_notices_locked();
  PyGILState_Release(gil);
}

bool tunebag_python_bridge_subscribe_notices(tunebag_python_notice_cb on_notice, void *ctx) {
  set_last_error(nullptr);
  if (on_notice == nullptr) {
    set_last_error("notice callback is required");
    return false;
  }
  if (!g_python_ready) {
    set_last_error("device core bridge not started");
    return false;
  }

  PyGILState_STATE gil = PyGILState_Ensure();
  unsubscribe_notices_locked();

  bool ok = false;
  PyObject *module = import_host_module();
  PyObject *subscribe = module != nullptr ? PyObject_GetAttrString(module, "bridge_subscribe_notices") : nullptr;
  Py_XDECREF(module);
  if (subscribe != nullptr) {
    g_notice_sink.cb = on_notice;
    g_notice_sink.ctx = ctx;
    PyObject *capsule = PyCapsule_New(&g_notice_sink, kNoticeSinkCapsule, nullptr);
    PyObject *callback = capsule != nullptr ? PyCFunction_New(&g_notice_method_def, capsule) : nullptr;
    Py_XDECREF(capsule);  // the function object keeps it alive
    PyObject *unsubscribe = callback != nullptr ? PyObject_CallFunctionObjArgs(subscribe, callback, nullptr) : nullptr;
    Py_XDECREF(callback);  // the Python subscriber keeps it alive
    if (unsubscribe != nullptr) {
      g_notice_unsubscribe = unsubscribe;
      ok = true;
    } else {
      g_notice_sink.cb = nullptr;
      g_notice_sink.ctx = nullptr;
    }
    Py_DECREF(subscribe);
  }
  if (!ok) {
    char *err = format_python_exception();
    set_last_error(err);
    tunebag_python_free_string(err);
  }
  PyGILState_Release(gil);
  return ok;
}
