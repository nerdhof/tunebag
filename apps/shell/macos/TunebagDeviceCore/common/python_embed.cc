#include "PythonEmbed.h"

#include <Python.h>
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
  PyErr_NormalizeException(&type, &value, &traceback);

  PyObject *module = PyImport_ImportModule("traceback");
  if (module == nullptr) {
    return strdup("Python exception (traceback import failed)");
  }
  PyObject *formatter = PyObject_GetAttrString(module, "format_exception");
  Py_DECREF(module);
  if (formatter == nullptr) {
    return strdup("Python exception (traceback.format_exception missing)");
  }

  PyObject *formatted = PyObject_CallFunctionObjArgs(formatter, type, value, traceback, nullptr);
  Py_DECREF(formatter);
  Py_DECREF(type);
  Py_DECREF(value);
  Py_DECREF(traceback);

  if (formatted == nullptr) {
    return strdup("Python exception (format failed)");
  }

  PyObject *joined = PyUnicode_Join(PyUnicode_FromString(""), formatted);
  Py_DECREF(formatted);
  return dup_utf8(joined);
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

static bool configure_python_home(void) {
  const char *home = getenv("PYTHONHOME");
  if (home == nullptr || home[0] == '\0') {
    return true;
  }

  PyStatus status;
  PyConfig config;
  PyConfig_InitPythonConfig(&config);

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

  PyEval_InitThreads();
  g_python_ready = true;
  return true;
}

static PyObject *import_host_module(void) {
  return PyImport_ImportModule("tunebag.device_shell_host");
}

char *tunebag_python_bridge_start(const char *name, const char *data_dir) {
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