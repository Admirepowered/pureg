/* =====================================================================
 * PureG runtime  (single header, header-only)
 *
 * PureG 程序与 PureG 编译器共用这一份运行时。
 * stage0(C 写成) 与 stage1(PureG 写成) 都调用同一批 pg_* 函数，
 * 所以两者对外部世界的语义天然一致。
 *
 * 顺序: 分配 -> 字符串构建器 -> 字符串 -> 向量 -> 输出 -> 文件
 * ===================================================================== */
#ifndef PG_RUNTIME_H
#define PG_RUNTIME_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ------------------------------------------------------------------ */
/* 进程参数                                                            */
/* ------------------------------------------------------------------ */
static int pg_argc = 0;
static char **pg_argv = (char **)0;

static int pg_os_argc(void) { return pg_argc; }

static const char *pg_os_arg(int i) {
  if (i < 0 || i >= pg_argc || !pg_argv) return "";
  return pg_argv[i];
}

/* ------------------------------------------------------------------ */
/* 分配（不回收：编译器是批处理进程）                                  */
/* ------------------------------------------------------------------ */
static void *pg_alloc(int n) {
  void *p;
  if (n <= 0) n = 1;
  p = calloc(1, (size_t)n);
  if (!p) {
    fprintf(stderr, "pg: out of memory (%d bytes)\n", n);
    exit(70);
  }
  return p;
}

/* ------------------------------------------------------------------ */
/* 字符串构建器                                                        */
/* ------------------------------------------------------------------ */
typedef struct {
  char *d;
  int n, cap;
} PgSb;

static PgSb *pg_sb_new(void) {
  PgSb *b = (PgSb *)pg_alloc(sizeof(PgSb));
  b->cap = 64;
  b->n = 0;
  b->d = (char *)pg_alloc(b->cap);
  b->d[0] = 0;
  return b;
}

static void pg_sb_reserve(PgSb *b, int extra) {
  if (b->n + extra + 1 > b->cap) {
    while (b->n + extra + 1 > b->cap) b->cap *= 2;
    b->d = (char *)realloc(b->d, (size_t)b->cap);
  }
}

static void pg_sb_push_char(PgSb *b, int c) {
  pg_sb_reserve(b, 1);
  b->d[b->n++] = (char)(c & 0xff);
  b->d[b->n] = 0;
}

static void pg_sb_push_str(PgSb *b, const char *s) {
  int n = s ? (int)strlen(s) : 0;
  int i;
  if (n == 0) return;
  pg_sb_reserve(b, n);
  for (i = 0; i < n; i++) b->d[b->n + i] = s[i];
  b->n += n;
  b->d[b->n] = 0;
}

static void pg_sb_push_int(PgSb *b, long long v) {
  char buf[32];
  snprintf(buf, sizeof buf, "%lld", v);
  pg_sb_push_str(b, buf);
}

static void pg_sb_push_float(PgSb *b, double v) {
  char buf[512];
  int i;
  int need = 0;
  snprintf(buf, sizeof buf, "%.17g", v);
  for (i = 0; buf[i]; i++)
    if (buf[i] == '.' || buf[i] == 'e' || buf[i] == 'E') need = 1;
  pg_sb_push_str(b, buf);
  if (!need) pg_sb_push_str(b, ".0");
}

static const char *pg_sb_str(PgSb *b) { return b ? b->d : ""; }
static int pg_sb_len(PgSb *b) { return b ? b->n : 0; }
/* 按下标读写单个字节（越界读返回 0，越界写忽略），与原生后端的 sb.at / sb.set 对应 */
static long long pg_sb_get(PgSb *b, long long i) {
  if (!b || i < 0 || i >= b->n) return 0;
  return (unsigned char)b->d[i];
}
static void pg_sb_set(PgSb *b, long long i, long long c) {
  if (!b || i < 0 || i >= b->n) return;
  b->d[i] = (char)(c & 0xff);
}

static void pg_sb_clear(PgSb *b) {
  if (!b) return;
  b->n = 0;
  b->d[0] = 0;
}

/* ------------------------------------------------------------------ */
/* 字符串（不可变）                                                    */
/* ------------------------------------------------------------------ */
static int pg_str_len(const char *s) { return s ? (int)strlen(s) : 0; }

static const char *pg_str_dup(const char *s) {
  int n = pg_str_len(s);
  char *r = (char *)pg_alloc(n + 1);
  if (n) memcpy(r, s, (size_t)n);
  r[n] = 0;
  return r;
}

static const char *pg_str_cat(const char *a, const char *b) {
  int na = pg_str_len(a), nb = pg_str_len(b);
  char *r = (char *)pg_alloc(na + nb + 1);
  if (na) memcpy(r, a, (size_t)na);
  if (nb) memcpy(r + na, b, (size_t)nb);
  r[na + nb] = 0;
  return r;
}

static int pg_str_eq(const char *a, const char *b) {
  if (!a) a = "";
  if (!b) b = "";
  return strcmp(a, b) == 0;
}

static int pg_str_char(const char *s, int i) {
  int n = pg_str_len(s);
  if (i < 0 || i >= n) return 0;
  return (int)(unsigned char)s[i];
}

/* s[a, b) */
static const char *pg_str_sub(const char *s, int a, int b) {
  int n = pg_str_len(s);
  int len;
  char *r;
  if (a < 0) a = 0;
  if (b > n) b = n;
  if (b < a) b = a;
  len = b - a;
  r = (char *)pg_alloc(len + 1);
  if (len) memcpy(r, s + a, (size_t)len);
  r[len] = 0;
  return r;
}

static int pg_str_index_of(const char *s, const char *sub) {
  const char *q;
  if (!s || !sub || !*sub) return 0;
  q = strstr(s, sub);
  return q ? (int)(q - s) : -1;
}

static int pg_str_starts_with(const char *s, const char *prefix) {
  int n = pg_str_len(prefix);
  if (!s || !prefix) return 0;
  return strncmp(s, prefix, (size_t)n) == 0;
}

static long long pg_to_int(const char *s) {
  if (!s) return 0;
  return (long long)atoll(s);
}

static double pg_to_float(const char *s) {
  if (!s) return 0;
  return atof(s);
}

static const char *pg_str_upper(const char *s) {
  int i;
  int n = pg_str_len(s);
  char *r = (char *)pg_alloc(n + 1);
  for (i = 0; i < n; i++) {
    int c = (unsigned char)s[i];
    r[i] = (char)((c >= 'a' && c <= 'z') ? c - 32 : c);
  }
  r[n] = 0;
  return r;
}

static const char *pg_str_trim(const char *s) {
  int a = 0;
  int b = pg_str_len(s);
  while (a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\n' || s[a] == '\r'))
    a++;
  while (b > a &&
         (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\n' || s[b - 1] == '\r'))
    b--;
  return pg_str_sub(s, a, b);
}

static const char *pg_str_replace_all(const char *s, const char *from,
                                      const char *to) {
  PgSb *b = pg_sb_new();
  int n = pg_str_len(from);
  int i = 0;
  int len = pg_str_len(s);
  if (n == 0) return pg_str_dup(s);
  while (i < len) {
    if (i + n <= len && strncmp(s + i, from, (size_t)n) == 0) {
      pg_sb_push_str(b, to);
      i += n;
    } else {
      pg_sb_push_char(b, (unsigned char)s[i]);
      i++;
    }
  }
  return pg_sb_str(b);
}

/* sb 的对外快照：必须拷贝，否则连续 push 会让先前的引用全部指向同一缓冲区 */
static const char *pg_sb_copy_str(PgSb *b) { return pg_str_dup(b ? b->d : ""); }

static const char *pg_str_from_char(int c) {
  char buf[2];
  buf[0] = (char)(c & 0xff);
  buf[1] = 0;
  return pg_str_dup(buf);
}

static const char *pg_int_str(long long v) {
  char buf[32];
  snprintf(buf, sizeof buf, "%lld", v);
  return pg_str_dup(buf);
}

static const char *pg_float_str(double v) {
  char buf[512];
  int i;
  int need = 0;
  int p = 0;
  snprintf(buf, sizeof buf, "%.17g", v);
  for (i = 0; buf[i]; i++)
    if (buf[i] == '.' || buf[i] == 'e' || buf[i] == 'E') need = 1;
  /* 简易处理：若是整数值形如 "12"，保持不变（与 %g 一致） */
  (void)p;
  if (!need) return pg_str_dup(buf);
  return pg_str_dup(buf);
}

/* ------------------------------------------------------------------ */
/* 向量                                                                */
/* ------------------------------------------------------------------ */
/* int[:] 的元素是 64 位：语言里 int 就是 64 位有符号整数（见 SPEC.md），
   原生 x64 后端的数组元素同样是 8 字节。 */
typedef struct {
  long long *d;
  int n, cap;
} PgIVec;
typedef struct {
  double *d;
  int n, cap;
} PgFVec;
typedef struct {
  char **d;
  int n, cap;
} PgSVec;
typedef struct {
  void **d;
  int n, cap;
} PgGVec;

static PgIVec *pg_ivec_new(void) {
  PgIVec *v = (PgIVec *)pg_alloc(sizeof(PgIVec));
  v->cap = 8;
  v->d = (long long *)pg_alloc((int)sizeof(long long) * v->cap);
  return v;
}
static void pg_ivec_push(PgIVec *v, long long x) {
  if (v->n == v->cap) {
    v->cap *= 2;
    v->d = (long long *)realloc(v->d, sizeof(long long) * (size_t)v->cap);
  }
  v->d[v->n++] = x;
}
static long long pg_ivec_get(PgIVec *v, int i) {
  if (!v || i < 0 || i >= v->n) return 0;
  return v->d[i];
}
static void pg_ivec_set(PgIVec *v, int i, long long x) {
  if (v && i >= 0 && i < v->n) v->d[i] = x;
}
static int pg_ivec_len(PgIVec *v) { return v ? v->n : 0; }
static void pg_ivec_truncate(PgIVec *v, int n) {
  if (v && n >= 0 && n < v->n) v->n = n;
}

static PgFVec *pg_fvec_new(void) {
  PgFVec *v = (PgFVec *)pg_alloc(sizeof(PgFVec));
  v->cap = 8;
  v->d = (double *)pg_alloc((int)sizeof(double) * v->cap);
  return v;
}
static void pg_fvec_push(PgFVec *v, double x) {
  if (v->n == v->cap) {
    v->cap *= 2;
    v->d = (double *)realloc(v->d, sizeof(double) * (size_t)v->cap);
  }
  v->d[v->n++] = x;
}
static double pg_fvec_get(PgFVec *v, int i) {
  if (!v || i < 0 || i >= v->n) return 0;
  return v->d[i];
}
static void pg_fvec_set(PgFVec *v, int i, double x) {
  if (v && i >= 0 && i < v->n) v->d[i] = x;
}
static int pg_fvec_len(PgFVec *v) { return v ? v->n : 0; }
static void pg_fvec_truncate(PgFVec *v, int n) {
  if (v && n >= 0 && n < v->n) v->n = n;
}

static PgSVec *pg_svec_new(void) {
  PgSVec *v = (PgSVec *)pg_alloc(sizeof(PgSVec));
  v->cap = 8;
  v->d = (char **)pg_alloc((int)sizeof(char *) * v->cap);
  return v;
}
static void pg_svec_push(PgSVec *v, const char *x) {
  if (v->n == v->cap) {
    v->cap *= 2;
    v->d = (char **)realloc(v->d, sizeof(char *) * (size_t)v->cap);
  }
  v->d[v->n++] = (char *)(x ? x : "");
}
static const char *pg_svec_get(PgSVec *v, int i) {
  if (!v || i < 0 || i >= v->n) return "";
  return v->d[i] ? v->d[i] : "";
}
static void pg_svec_set(PgSVec *v, int i, const char *x) {
  if (v && i >= 0 && i < v->n) v->d[i] = (char *)(x ? x : "");
}
static int pg_svec_len(PgSVec *v) { return v ? v->n : 0; }
static void pg_svec_truncate(PgSVec *v, int n) {
  if (v && n >= 0 && n < v->n) v->n = n;
}

static PgGVec *pg_gvec_new(void) {
  PgGVec *v = (PgGVec *)pg_alloc(sizeof(PgGVec));
  v->cap = 8;
  v->d = (void **)pg_alloc((int)sizeof(void *) * v->cap);
  return v;
}
static void pg_gvec_push(PgGVec *v, void *x) {
  if (v->n == v->cap) {
    v->cap *= 2;
    v->d = (void **)realloc(v->d, sizeof(void *) * (size_t)v->cap);
  }
  v->d[v->n++] = x;
}
static void *pg_gvec_get(PgGVec *v, int i) {
  if (!v || i < 0 || i >= v->n) return (void *)0;
  return v->d[i];
}
static void pg_gvec_set(PgGVec *v, int i, void *x) {
  if (v && i >= 0 && i < v->n) v->d[i] = x;
}
static int pg_gvec_len(PgGVec *v) { return v ? v->n : 0; }
static void pg_gvec_truncate(PgGVec *v, int n) {
  if (v && n >= 0 && n < v->n) v->n = n;
}

/* ------------------------------------------------------------------ */
/* 输出                                                                */
/* ------------------------------------------------------------------ */
static void pg_print_str(const char *s) {
  fputs(s ? s : "", stdout);
  fputc('\n', stdout);
}
static void pg_print_int(long long v) { printf("%lld\n", v); }
static void pg_print_char(int c) { printf("%c", c); fflush(stdout); }
static void pg_print_float(double v) { printf("%g\n", v); }
static void pg_print_bool(int v) { fputs(v ? "true\n" : "false\n", stdout); }

static void pg_write_str(const char *s) { fputs(s ? s : "", stdout); }

static void pg_eprint_str(const char *s) {
  fputs(s ? s : "", stderr);
  fputc('\n', stderr);
}
static void pg_eprint_int(long long v) { fprintf(stderr, "%lld\n", v); }

/* ------------------------------------------------------------------ */
/* 文件                                                                */
/* ------------------------------------------------------------------ */
static int pg_file_exists(const char *path) {
  FILE *f;
  if (!path) return 0;
  f = fopen(path, "rb");
  if (!f) return 0;
  fclose(f);
  return 1;
}

static const char *pg_read_file(const char *path) {
  FILE *f;
  long size;
  int nread;
  char *buf;
  if (!path) return "";
  f = fopen(path, "rb");
  if (!f) return "";
  fseek(f, 0, SEEK_END);
  size = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (size < 0) size = 0;
  buf = (char *)pg_alloc((int)size + 1);
  nread = (int)fread(buf, 1, (size_t)size, f);
  buf[nread] = 0;
  fclose(f);
  return buf;
}

static int pg_write_file(const char *path, const char *content) {
  FILE *f;
  if (!path) return 0;
  f = fopen(path, "wb");
  if (!f) return 0;
  if (content) fputs(content, f);
  fclose(f);
  return 1;
}

static int pg_run(const char *cmd) { return system(cmd); }

/* 二进制写：编译器要直接产出 .exe，必须能写任意字节 */
static int pg_write_bytes(const char *path, PgIVec *bytes) {
  FILE *f;
  int i;
  if (!path) return 0;
  f = fopen(path, "wb");
  if (!f) return 0;
  for (i = 0; i < pg_ivec_len(bytes); i++) fputc(pg_ivec_get(bytes, i) & 0xff, f);
  fclose(f);
  return 1;
}

#endif /* PG_RUNTIME_H */
