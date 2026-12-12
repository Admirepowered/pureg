/* =====================================================================
 * stage0/pg0.c   PureG bootstrap compiler (written in C)
 *
 *   source --lex--> tokens --parse--> AST --check--> typed AST --emit--> C
 *
 * 这是与 self/pgc.pg 等价的 C 实现。输出必须逐字节确定：
 * 模块按导入的后序 DFS 顺序、函数按声明顺序、无哈希遍历。
 * ===================================================================== */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "pg_runtime.h"

/* ===================================================================== */
/* 0. 小工具                                                             */
/* ===================================================================== */
static const char *cur_file = "";

static void die(const char *msg) {
  fflush(stdout);
  fprintf(stderr, "pg0: %s: %s\n", cur_file, msg);
  exit(1);
}

static void die_at(int line, const char *msg) {
  char buf[512];
  snprintf(buf, sizeof buf, "line %d: %s", line, msg);
  die(buf);
}


static int seq(const char *a, const char *b) {
  if (!a) a = "";
  if (!b) b = "";
  return strcmp(a, b) == 0;
}

/* ===================================================================== */
/* 1. 词法                                                               */
/* ===================================================================== */
enum { T_EOF = 0, T_ID, T_INT, T_FLOAT, T_STR, T_PUNCT, T_KW };

typedef struct {
  int kind;
  const char *text;
  long long ival;
  double fval;
  int line;
} Tok;

static Tok *toks = (Tok *)0;
static int ntoks = 0;

static const char *KEYWORDS[] = {
    "import", "public", "fn",    "let",      "var",    "if",   "else",
    "while",  "break",  "continue", "return", "true", "false", "void",
    "int",    "float",  "string", "bool",    "struct", (const char *)0};

static int is_keyword(const char *s) {
  int i = 0;
  while (KEYWORDS[i]) {
    if (strcmp(KEYWORDS[i], s) == 0) return 1;
    i++;
  }
  return 0;
}

static int is_type_keyword(const char *s) {
  return seq(s, "int") || seq(s, "float") || seq(s, "string") || seq(s, "bool") ||
         seq(s, "void");
}

static int is_digit(int c) { return c >= '0' && c <= '9'; }

static int is_alpha(int c) {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

static int is_alnum(int c) { return is_alpha(c) || is_digit(c); }

static int is_hex(int c) {
  return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
         (c >= 'A' && c <= 'F');
}

static void tok_push(int kind, const char *text, int line) {
  static int cap = 0;
  if (ntoks == cap) {
    cap = cap ? cap * 2 : 512;
    toks = (Tok *)realloc(toks, sizeof(Tok) * (size_t)cap);
  }
  toks[ntoks].kind = kind;
  toks[ntoks].text = text;
  toks[ntoks].ival = 0;
  toks[ntoks].fval = 0;
  toks[ntoks].line = line;
  ntoks++;
}

static void lex(const char *src) {
  int i = 0;
  int line = 1;
  int n = (int)strlen(src);

  while (i < n) {
    int c = (unsigned char)src[i];

    if (c == '\n') {
      line++;
      i++;
      continue;
    }
    if (c == ' ' || c == '\t' || c == '\r') {
      i++;
      continue;
    }
    if (c == '/' && i + 1 < n && src[i + 1] == '/') {
      while (i < n && src[i] != '\n') i++;
      continue;
    }
    if (c == '/' && i + 1 < n && src[i + 1] == '*') {
      i += 2;
      while (i + 1 < n && !(src[i] == '*' && src[i + 1] == '/')) {
        if (src[i] == '\n') line++;
        i++;
      }
      i += 2;
      continue;
    }
    if (is_alpha(c)) {
      int a = i;
      while (i < n && is_alnum((unsigned char)src[i])) i++;
      {
        const char *w = pg_str_sub(src, a, i);
        tok_push(is_keyword(w) ? T_KW : T_ID, w, line);
      }
      continue;
    }
    if (c == '0' && i + 1 < n && (src[i + 1] == 'x' || src[i + 1] == 'X')) {
      int a = i;
      long long v = 0;
      i += 2;
      while (i < n && is_hex((unsigned char)src[i])) {
        int d = (unsigned char)src[i];
        if (d >= '0' && d <= '9') v = v * 16 + (d - '0');
        else if (d >= 'a' && d <= 'f') v = v * 16 + (d - 'a' + 10);
        else v = v * 16 + (d - 'A' + 10);
        i++;
      }
      if (i == a + 2) die_at(line, "malformed hex literal");
      (void)a;
      tok_push(T_INT, pg_str_sub(src, a, i), line);
      toks[ntoks - 1].ival = v;
      continue;
    }
    if (is_digit(c)) {
      int a = i;
      int isf = 0;
      while (i < n && is_digit((unsigned char)src[i])) i++;
      if (i + 1 < n && src[i] == '.' && is_digit((unsigned char)src[i + 1])) {
        isf = 1;
        i++;
        while (i < n && is_digit((unsigned char)src[i])) i++;
      }
      if (i < n && (src[i] == 'e' || src[i] == 'E')) {
        int j = i + 1;
        if (j < n && (src[j] == '+' || src[j] == '-')) j++;
        if (j < n && is_digit((unsigned char)src[j])) {
          isf = 1;
          i = j;
          while (i < n && is_digit((unsigned char)src[i])) i++;
        }
      }
      {
        const char *w = pg_str_sub(src, a, i);
        if (isf) {
          tok_push(T_FLOAT, w, line);
          toks[ntoks - 1].fval = atof(w);
        } else {
          tok_push(T_INT, w, line);
          toks[ntoks - 1].ival = (long long)atoll(w);
        }
      }
      continue;
    }
    if (c == '"') {
      PgSb *b = pg_sb_new();
      i++;
      while (i < n && src[i] != '"') {
        if (src[i] == '\\' && i + 1 < n) {
          int e = (unsigned char)src[i + 1];
          i += 2;
          if (e == 'n')
            pg_sb_push_char(b, '\n');
          else if (e == 't')
            pg_sb_push_char(b, '\t');
          else if (e == 'r')
            pg_sb_push_char(b, '\r');
          else if (e == '0')
            pg_sb_push_char(b, 0);
          else if (e == '\\')
            pg_sb_push_char(b, '\\');
          else if (e == '"')
            pg_sb_push_char(b, '"');
          else {
            pg_sb_push_char(b, '\\');
            pg_sb_push_char(b, e);
          }
          continue;
        }
        if (src[i] == '\n') line++;
        pg_sb_push_char(b, (unsigned char)src[i]);
        i++;
      }
      if (i >= n) die_at(line, "unterminated string literal");
      i++;
      tok_push(T_STR, pg_sb_str(b), line);
      continue;
    }
    /* 逻辑右移 >>> 必须先于两字符的 >> 匹配 */
    if (c == '>' && i + 2 < n && src[i + 1] == '>' && src[i + 2] == '>') {
      tok_push(T_PUNCT, ">>>", line);
      i += 3;
      continue;
    }
    {
      const char *two = pg_str_sub(src, i, i + 2);
      if (seq(two, "==") || seq(two, "!=") || seq(two, "<=") || seq(two, ">=") ||
          seq(two, "&&") || seq(two, "||") || seq(two, "+=") || seq(two, "-=") ||
          seq(two, "*=") || seq(two, "/=") || seq(two, "++") || seq(two, "--") ||
          seq(two, "<<") || seq(two, ">>")) {
        tok_push(T_PUNCT, two, line);
        i += 2;
        continue;
      }
    }
    if (strchr("+-*/%=<>!(){}[],.:&|^", c) != NULL) {
      tok_push(T_PUNCT, pg_str_sub(src, i, i + 1), line);
      i++;
      continue;
    }
    {
      char buf[96];
      snprintf(buf, sizeof buf, "unexpected character '%c' (0x%02X)", c, c);
      die_at(line, buf);
    }
  }
  tok_push(T_EOF, "", line);
}

/* ===================================================================== */
/* 2. AST                                                                */
/* ===================================================================== */
enum {
  N_MODULE = 1, /* sval=name  kids=[decl...]          */
  N_IMPORT,     /* sval=name                          */
  N_GLOBAL,     /* sval=name tname=type kids=[init?]  */
  N_FUNC,       /* sval=name tname=ret ival=public    */
  N_STRUCT,     /* sval=name kids=[field...]          */
  N_FIELD,      /* sval=name tname=type  (struct field)*/
  N_PARAM,      /* sval=name tname=type               */
  N_BLOCK,
  N_LET,        /* sval=name tname=type ival=mut kids=[init?] */
  N_IF,         /* kids=[cond, then, else?]           */
  N_WHILE,      /* kids=[cond, body]                  */
  N_BREAK,
  N_CONTINUE,
  N_RET,        /* kids=[expr?]                       */
  N_ASSIGN,     /* sval=op kids=[lhs, rhs]            */
  N_EXPRSTMT,   /* kids=[expr]                        */
  N_INT,
  N_FLOAT,
  N_STR,
  N_BOOL,
  N_IDENT,
  N_TYPENAME,   /* sval=type  ( `return float` 之类的零值返回 ) */
  N_BIN,        /* sval=op kids=[l,r]                 */
  N_UN,         /* sval=op kids=[e]                   */
  N_CALL,       /* kids=[callee, args...]             */
  N_INDEX,      /* kids=[base, idx]                   */
  N_FIELDACC,   /* sval=name kids=[base]              */
  N_ARRLIT      /* kids=[elem...]                     */
};

typedef struct Node Node;
struct Node {
  long long kind;
  const char *sval;
  const char *tname;  /* 表达式/变量/函数 的类型（checker 填充） */
  const char *csym;   /* 调用解析出的 C 符号 */
  long long ival;
  double fval;
  long long line;
  PgGVec *kids;
};


typedef struct {
  const char *name;
  Node *ast;
} Mod;

typedef struct {
  const char *mod;
  const char *name;
  const char *ret;
  PgSVec *ptypes;
  PgSVec *pnames;
} FnSig;

typedef struct {
  const char *name;
  PgSVec *fnames;
  PgSVec *ftypes;
} StructSig;

/* 前向声明：C 里必须显式声明，PureG 的 self/pgc.pg 靠全局原型表
   自动可见，所以这些声明只存在于 stage0。 */
static Node *parse_expr(void);
static Node *parse_stmt(void);
static Node *parse_block(void);
static Node *parse_unary(void);
static Node *parse_bitshift(void);
static Node *parse_bitand(void);
static Node *parse_bitxor(void);
static Node *parse_bitor(void);
static Node *parse_primary(void);
static Node *parse_postfix(void);
static const char *check_expr(Node *e, const char *hint);
static void gen_expr(Node *e);
static void gen_stmt(Node *s);
static void gen_block_body(Node *b);
static void check_stmt(Node *s);
static void check_block(Node *b);
static void check_decl(Node *n);
static void check_assign(Node *s);
static void gen_if_chain(Node *s);
static void gen_decl(Node *n);
static void gen_assign(Node *s);
static void gen_os_call(Node *e, const char *fn);
static void gen_method(Node *e, Node *recv, const char *m);
static void gen_to_str(Node *e);
static void emit_struct_def(StructSig *s);
static void emitProto(FnSig *f);
static void emitFunc(Node *fn, const char *mod);
static Node *parse_module(const char *name);
static Node *parse_func(void);
static Node *parse_struct(void);
static const char *parse_type(void);
static const char *expect_id(void);
static const char *expect_member(void);
static const char *check_call(Node *e, const char *hint);
static void load_module(const char *path);
static const char *c_type(const char *t);
static void NL(void);
static void E(const char *s);
static void Ef(const char *fmt, ...);
static void scope_push(void);
static int scope_find(const char *name);
static void scope_add(const char *name, const char *type, int mut, int line);
static int scope_mark(void);
static void scope_restore(int mark);
static const char *array_elem(const char *t);
static int is_array_type(const char *t);
static const char *vec_new_fn(const char *t);
static const char *vec_push_fn(const char *t);
static const char *vec_get_fn(const char *t);
static const char *vec_set_fn(const char *t);
static const char *vec_len_fn(const char *t);
static const char *vec_trunc_fn(const char *t);
static int vec_elem_needs_cast(const char *arrtype);
static StructSig *find_struct(const char *name);
static FnSig *find_fn(const char *mod, const char *name);
static int has_struct(const char *name);
static int has_fn(const char *mod, const char *name);
static int has_mod(const char *name);
static const char *find_global(const char *name, int *found);
static const char *find_global_in_mod(const char *mod, const char *name);
static const char *find_global_type_in_mod(const char *mod, const char *name);
static const char *find_global_type(const char *name);
static const char *strip_ext(const char *path);
static const char *dirname_of(const char *path);
static const char *resolve_import(const char *from_file, const char *name);
static void emit_global(const char *mod, Node *d);
static void emit_init(const char *mod, Node *m);
static int hex_digit(int v);
static const char *c_escape(const char *s);
static const char *arith_result(const char *a, const char *b, int line);
static int is_type_keyword(const char *s);

static Node *mk(long long kind) {
  Node *n = (Node *)pg_alloc(sizeof(Node));
  n->kind = kind;
  n->sval = "";
  n->tname = "";
  n->csym = "";
  n->ival = 0;
  n->fval = 0;
  n->line = 0;
  n->kids = pg_gvec_new();
  return n;
}
static Node *mk1(long long kind, const char *s) {
  Node *n = mk(kind);
  n->sval = s ? s : "";
  return n;
}
static void addk(Node *n, Node *k) { pg_gvec_push(n->kids, (void *)k); }
static Node *kid(Node *n, int i) { return (Node *)pg_gvec_get(n->kids, i); }
static int nkids(Node *n) { return pg_gvec_len(n->kids); }

/* ===================================================================== */
/* 3. 语法分析                                                           */
/* ===================================================================== */
static int p = 0;

static Tok *cur(void) { return &toks[p]; }
static Tok *peek(int k) {
  int i = p + k;
  if (i >= ntoks) i = ntoks - 1;
  return &toks[i];
}
static int is_punct(const char *s) {
  return cur()->kind == T_PUNCT && seq(cur()->text, s);
}
static int is_kw(const char *s) { return cur()->kind == T_KW && seq(cur()->text, s); }
static void expect_punct(const char *s) {
  if (!is_punct(s)) {
    char buf[160];
    snprintf(buf, sizeof buf, "expected '%s' but got '%s'", s, cur()->text);
    die_at(cur()->line, buf);
  }
  p++;
}
static const char *expect_id(void) {
  if (cur()->kind != T_ID) {
    char buf[160];
    snprintf(buf, sizeof buf, "expected identifier but got '%s'", cur()->text);
    die_at(cur()->line, buf);
  }
  return toks[p++].text;
}

/* '.' 后面允许关键字（例如 .int() .float() .str()） */
static const char *expect_member(void) {
  if (cur()->kind == T_ID || cur()->kind == T_KW) return toks[p++].text;
  {
    char buf[160];
    snprintf(buf, sizeof buf, "expected member name but got '%s'", cur()->text);
    die_at(cur()->line, buf);
  }
  return "";
}

static Node *parse_stmt(void);
static Node *parse_expr(void);

/* type := (typekw | ID) ('[' ':' ']')?  */
static const char *parse_type(void) {
  const char *base;
  if (cur()->kind == T_KW && is_type_keyword(cur()->text)) {
    base = cur()->text;
    p++;
  } else if (cur()->kind == T_ID) {
    base = cur()->text;
    p++;
    /* mod.Type 形式的限定类型名 */
    if (is_punct(".") && peek(1)->kind == T_ID) {
      p++;
      base = cur()->text;
      p++;
    }
  } else {
    die_at(cur()->line, "expected a type name");
    return "";
  }
  if (is_punct("[")) {
    if (!(peek(1)->kind == T_PUNCT && seq(peek(1)->text, ":"))) {
      die_at(cur()->line, "array type must be written T[:]");
    }
    p += 3;
    return pg_str_cat(base, "[:]");
  }
  return base;
}

static Node *parse_block(void) {
  Node *b = mk(N_BLOCK);
  expect_punct("{");
  while (!is_punct("}")) {
    if (cur()->kind == T_EOF) die_at(cur()->line, "unexpected end of file inside block");
    addk(b, parse_stmt());
  }
  expect_punct("}");
  return b;
}

static Node *parse_primary(void) {
  Tok *t = cur();
  if (t->kind == T_INT) {
    /* sval 留着字面量的原始文本，与 pgc.pg 保持一致 */
    Node *n = mk1(N_INT, t->text);
    n->ival = t->ival;
    n->line = t->line;
    p++;
    return n;
  }
  if (t->kind == T_FLOAT) {
    Node *n = mk(N_FLOAT);
    n->fval = t->fval;
    n->line = t->line;
    p++;
    return n;
  }
  if (t->kind == T_STR) {
    Node *n = mk1(N_STR, t->text);
    n->line = t->line;
    p++;
    return n;
  }
  if (is_kw("true") || is_kw("false")) {
    Node *n = mk(N_BOOL);
    n->ival = is_kw("true") ? 1 : 0;
    n->line = t->line;
    p++;
    return n;
  }
  if (t->kind == T_ID) {
    Node *n = mk1(N_IDENT, t->text);
    n->line = t->line;
    p++;
    return n;
  }
  if (t->kind == T_KW && is_type_keyword(t->text)) {
    Node *n = mk1(N_TYPENAME, t->text);
    n->line = t->line;
    p++;
    return n;
  }
  if (is_punct("(")) {
    Node *e;
    p++;
    e = parse_expr();
    expect_punct(")");
    return e;
  }
  if (is_punct("[")) {
    Node *n = mk(N_ARRLIT);
    n->line = t->line;
    p++;
    while (!is_punct("]")) {
      addk(n, parse_expr());
      if (is_punct(","))
        p++;
      else
        break;
    }
    expect_punct("]");
    return n;
  }
  {
    char buf[160];
    snprintf(buf, sizeof buf, "unexpected token '%s' in expression", t->text);
    die_at(t->line, buf);
  }
  return (Node *)0;
}

static Node *parse_postfix(void) {
  Node *e = parse_primary();
  for (;;) {
    if (is_punct("(")) {
      Node *call = mk(N_CALL);
      call->line = cur()->line;
      addk(call, e);
      p++;
      while (!is_punct(")")) {
        addk(call, parse_expr());
        if (is_punct(","))
          p++;
        else
          break;
      }
      expect_punct(")");
      e = call;
      continue;
    }
    if (is_punct(".")) {
      Node *fa;
      int ln = cur()->line;
      p++;
      fa = mk(N_FIELDACC);
      fa->line = ln;
      fa->sval = expect_member();
      addk(fa, e);
      e = fa;
      continue;
    }
    if (is_punct("[")) {
      Node *ix = mk(N_INDEX);
      ix->line = cur()->line;
      p++;
      addk(ix, e);
      addk(ix, parse_expr());
      expect_punct("]");
      e = ix;
      continue;
    }
    break;
  }
  return e;
}

static Node *parse_unary(void) {
  if (is_punct("!") || is_punct("-")) {
    Node *n = mk(N_UN);
    n->sval = cur()->text;
    n->line = cur()->line;
    n->ival = 0;
    p++;
    addk(n, parse_unary());
    return n;
  }
  return parse_postfix();
}

static Node *bin_node(const char *op, Node *l, Node *r) {
  Node *n = mk(N_BIN);
  n->sval = op;
  addk(n, l);
  addk(n, r);
  return n;
}

/* 注意：绝不能在函数实参里写 toks[p++] 再调用会推进 p 的解析函数，
   C 的实参求值顺序未定义，会读到错位的 token。 */
#define PARSE_BIN_LOOP(cond, next)          \
  do {                                      \
    while (cond) {                          \
      const char *op_ = cur()->text;        \
      p++;                                  \
      l = bin_node(op_, l, next());         \
    }                                       \
  } while (0)

static Node *parse_mul(void) {
  Node *l = parse_unary();
  PARSE_BIN_LOOP(is_punct("*") || is_punct("/") || is_punct("%"), parse_unary);
  return l;
}
static Node *parse_add(void) {
  Node *l = parse_mul();
  PARSE_BIN_LOOP(is_punct("+") || is_punct("-"), parse_mul);
  return l;
}
static Node *parse_bitshift(void) {
  Node *l = parse_add();
  PARSE_BIN_LOOP(is_punct("<<") || is_punct(">>") || is_punct(">>>"), parse_add);
  return l;
}
static Node *parse_bitand(void) {
  Node *l = parse_bitshift();
  PARSE_BIN_LOOP(is_punct("&"), parse_bitshift);
  return l;
}
static Node *parse_bitxor(void) {
  Node *l = parse_bitand();
  PARSE_BIN_LOOP(is_punct("^"), parse_bitand);
  return l;
}
static Node *parse_bitor(void) {
  Node *l = parse_bitxor();
  PARSE_BIN_LOOP(is_punct("|"), parse_bitxor);
  return l;
}
static Node *parse_rel(void) {
  Node *l = parse_bitor();
  PARSE_BIN_LOOP(is_punct("<") || is_punct("<=") || is_punct(">") || is_punct(">="),
                 parse_bitor);
  return l;
}
static Node *parse_eq(void) {
  Node *l = parse_rel();
  PARSE_BIN_LOOP(is_punct("==") || is_punct("!="), parse_rel);
  return l;
}
static Node *parse_and(void) {
  Node *l = parse_eq();
  PARSE_BIN_LOOP(is_punct("&&"), parse_eq);
  return l;
}
static Node *parse_or(void) {
  Node *l = parse_and();
  PARSE_BIN_LOOP(is_punct("||"), parse_and);
  return l;
}

static Node *parse_expr(void) { return parse_or(); }

/* 声明 or 语句 */
static Node *parse_stmt(void) {
  if (is_kw("let") || is_kw("var")) {
    int mut = is_kw("var");
    Node *n;
    p++;
    n = mk(N_LET);
    n->ival = mut;
    n->line = cur()->line;
    n->sval = expect_id();
    if (is_punct(":")) {
      p++;
      n->tname = parse_type();
    }
    if (is_punct("=")) {
      p++;
      addk(n, parse_expr());
    }
    return n;
  }
  /* C 风格的局部声明：  T name [= expr] */
  if ((cur()->kind == T_KW && is_type_keyword(cur()->text)) ||
      (cur()->kind == T_ID && peek(1)->kind == T_ID)) {
    const char *t = parse_type();
    Node *n = mk(N_LET);
    n->ival = 1;
    n->line = cur()->line;
    n->sval = expect_id();
    n->tname = t;
    if (is_punct("=")) {
      p++;
      addk(n, parse_expr());
    }
    return n;
  }
  if (is_kw("if")) {
    Node *n = mk(N_IF);
    n->line = cur()->line;
    p++;
    addk(n, parse_expr());
    addk(n, parse_block());
    if (is_kw("else")) {
      p++;
      if (is_kw("if"))
        addk(n, parse_stmt());
      else
        addk(n, parse_block());
    }
    return n;
  }
  if (is_kw("while")) {
    Node *n = mk(N_WHILE);
    n->line = cur()->line;
    p++;
    addk(n, parse_expr());
    addk(n, parse_block());
    return n;
  }
  if (is_kw("break")) {
    p++;
    return mk(N_BREAK);
  }
  if (is_kw("continue")) {
    p++;
    return mk(N_CONTINUE);
  }
  if (is_kw("return")) {
    Node *n = mk(N_RET);
    n->line = cur()->line;
    p++;
    if (!is_punct("}") && !is_punct(",")) addk(n, parse_expr());
    return n;
  }
  {
    Node *e = parse_expr();
    int ln = cur()->line;
    if (is_punct("=") || is_punct("+=") || is_punct("-=") || is_punct("*=") ||
        is_punct("/=")) {
      Node *a = mk(N_ASSIGN);
      a->sval = cur()->text;
      a->line = ln;
      p++;
      addk(a, e);
      addk(a, parse_expr());
      return a;
    }
    if (is_punct("++") || is_punct("--")) {
      Node *a = mk(N_ASSIGN);
      a->sval = cur()->text;
      a->line = ln;
      p++;
      addk(a, e);
      addk(a, mk(N_INT));
      return a;
    }
    {
      Node *s = mk(N_EXPRSTMT);
      s->line = ln;
      addk(s, e);
      return s;
    }
  }
}

static Node *parse_func(void) {
  Node *f = mk(N_FUNC);
  f->ival = 0;
  if (is_kw("public")) {
    f->ival = 1;
    p++;
  }
  if (!is_kw("fn")) die_at(cur()->line, "expected 'fn'");
  p++;
  f->tname = parse_type();
  f->sval = expect_id();
  f->line = cur()->line;
  expect_punct("(");
  while (!is_punct(")")) {
    Node *pm = mk(N_PARAM);
    pm->tname = parse_type();
    pm->sval = expect_id();
    addk(f, pm);
    if (is_punct(","))
      p++;
    else
      break;
  }
  expect_punct(")");
  addk(f, parse_block());
  return f;
}

static Node *parse_struct(void) {
  Node *s = mk(N_STRUCT);
  if (is_kw("public")) p++;
  if (!is_kw("struct")) die_at(cur()->line, "expected 'struct'");
  p++;
  s->sval = expect_id();
  expect_punct("{");
  while (!is_punct("}")) {
    Node *fd = mk(N_FIELD);
    if (is_kw("public")) p++;
    fd->tname = parse_type();
    fd->sval = expect_id();
    addk(s, fd);
  }
  expect_punct("}");
  return s;
}

static Node *parse_module(const char *name) {
  Node *m = mk(N_MODULE);
  m->sval = name;
  while (cur()->kind != T_EOF) {
    if (is_kw("import")) {
      Node *im = mk(N_IMPORT);
      p++;
      im->sval = expect_id();
      addk(m, im);
      continue;
    }
    if (is_kw("public") && peek(1)->kind == T_KW && seq(peek(1)->text, "struct")) {
      p++; /* public */
      addk(m, parse_struct());
      continue;
    }
    if (is_kw("struct")) {
      addk(m, parse_struct());
      continue;
    }
    if (is_kw("public") || is_kw("fn")) {
      addk(m, parse_func());
      continue;
    }
    if (is_kw("var") || is_kw("let")) {
      Node *g = mk(N_GLOBAL);
      g->ival = is_kw("var") ? 1 : 0;
      p++;
      g->sval = expect_id();
      expect_punct(":");
      g->tname = parse_type();
      if (is_punct("=")) {
        p++;
        addk(g, parse_expr());
      }
      addk(m, g);
      continue;
    }
    {
      char buf[192];
      snprintf(buf, sizeof buf, "unexpected top-level token '%s'", cur()->text);
      die_at(cur()->line, buf);
    }
  }
  return m;
}

/* ===================================================================== */
/* 4. 模块表                                                             */
/* ===================================================================== */

static PgGVec *mods = (PgGVec *)0;
static PgGVec *fns = (PgGVec *)0;
static PgGVec *structs = (PgGVec *)0;

static int is_array_type(const char *t) {
  int n = (int)strlen(t);
  return n >= 3 && seq(t + n - 3, "[:]");
}
static const char *array_elem(const char *t) {
  int n = (int)strlen(t);
  if (n < 3) return "";
  return pg_str_sub(t, 0, n - 3);
}
static const char *array_of(const char *elem) { return pg_str_cat(elem, "[:]"); }

static StructSig *find_struct(const char *name) {
  int i;
  if (!name || !strlen(name)) return (StructSig *)0;
  for (i = 0; i < pg_gvec_len(structs); i++) {
    StructSig *s = (StructSig *)pg_gvec_get(structs, i);
    if (seq(s->name, name)) return s;
  }
  return (StructSig *)0;
}

static FnSig *find_fn(const char *mod, const char *name) {
  int i;
  for (i = 0; i < pg_gvec_len(fns); i++) {
    FnSig *f = (FnSig *)pg_gvec_get(fns, i);
    if (seq(f->mod, mod) && seq(f->name, name)) return f;
  }
  return (FnSig *)0;
}

static int has_mod(const char *name) {
  int i;
  for (i = 0; i < pg_gvec_len(mods); i++) {
    Mod *m = (Mod *)pg_gvec_get(mods, i);
    if (seq(m->name, name)) return 1;
  }
  return 0;
}

static int has_struct(const char *name) {
  return find_struct(name) != (StructSig *)0;
}

static int has_fn(const char *mod, const char *name) {
  return find_fn(mod, name) != (FnSig *)0;
}

/* C 类型映射（结构体一律是指针） */
static const char *c_type(const char *t) {
  if (seq(t, "int")) return "long long";
  if (seq(t, "float")) return "double";
  if (seq(t, "string")) return "const char *";
  if (seq(t, "bool")) return "int";
  if (seq(t, "void")) return "void";
  if (seq(t, "sb")) return "PgSb *";
  if (is_array_type(t)) {
    const char *e = array_elem(t);
    if (seq(e, "int")) return "PgIVec *";
    if (seq(e, "float")) return "PgFVec *";
    if (seq(e, "string")) return "PgSVec *";
    return "PgGVec *";
  }
  return pg_str_cat(t, " *");
}

static const char *vec_new_fn(const char *t) {
  const char *e = array_elem(t);
  if (seq(e, "int")) return "pg_ivec_new";
  if (seq(e, "float")) return "pg_fvec_new";
  if (seq(e, "string")) return "pg_svec_new";
  return "pg_gvec_new";
}
static const char *vec_push_fn(const char *t) {
  const char *e = array_elem(t);
  if (seq(e, "int")) return "pg_ivec_push";
  if (seq(e, "float")) return "pg_fvec_push";
  if (seq(e, "string")) return "pg_svec_push";
  return "pg_gvec_push";
}
static const char *vec_get_fn(const char *t) {
  const char *e = array_elem(t);
  if (seq(e, "int")) return "pg_ivec_get";
  if (seq(e, "float")) return "pg_fvec_get";
  if (seq(e, "string")) return "pg_svec_get";
  return "pg_gvec_get";
}
static const char *vec_set_fn(const char *t) {
  const char *e = array_elem(t);
  if (seq(e, "int")) return "pg_ivec_set";
  if (seq(e, "float")) return "pg_fvec_set";
  if (seq(e, "string")) return "pg_svec_set";
  return "pg_gvec_set";
}
static const char *vec_len_fn(const char *t) {
  const char *e = array_elem(t);
  if (seq(e, "int")) return "pg_ivec_len";
  if (seq(e, "float")) return "pg_fvec_len";
  if (seq(e, "string")) return "pg_svec_len";
  return "pg_gvec_len";
}
/* 结构体数组拿元素时要强转 */
static int vec_elem_needs_cast(const char *arrtype) {
  const char *e = array_elem(arrtype);
  return !(seq(e, "int") || seq(e, "float") || seq(e, "string"));
}

/* ===================================================================== */
/* 5. 作用域 + 类型检查（把类型写回节点的 tname）                        */
/* ===================================================================== */
typedef struct {
  PgSVec *names;
  PgSVec *types;
  PgIVec *mut;
} Scope;

static Scope SC_STORE;
static Scope *sc = &SC_STORE;
static const char *cur_mod = "";
static const char *cur_ret = "void";

static void scope_push(void) {
  sc->names = pg_svec_new();
  sc->types = pg_svec_new();
  sc->mut = pg_ivec_new();
}

static int scope_find(const char *name) {
  int i;
  for (i = pg_svec_len(sc->names) - 1; i >= 0; i--)
    if (seq(pg_svec_get(sc->names, i), name)) return i;
  return -1;
}

static int scope_mark(void) { return pg_svec_len(sc->names); }

static void scope_restore(int mark) {
  pg_svec_truncate(sc->names, mark);
  pg_svec_truncate(sc->types, mark);
  pg_ivec_truncate(sc->mut, mark);
}

static void scope_add(const char *name, const char *type, int mut, int line) {
  if (scope_find(name) >= 0) {
    char buf[192];
    snprintf(buf, sizeof buf, "variable '%s' redeclared in the same block", name);
    die_at(line, buf);
  }
  pg_svec_push(sc->names, name);
  pg_svec_push(sc->types, type);
  pg_ivec_push(sc->mut, mut);
}

/* 全局变量符号 */
static const char *find_global_in_mod(const char *mod, const char *name) {
  int mi, i;
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    if (!seq(m->name, mod)) continue;
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_GLOBAL && seq(d->sval, name))
        return pg_str_cat(pg_str_cat(pg_str_cat("g_", m->name), pg_str_cat("_", name)), "");
    }
  }
  return (const char *)0;
}

static const char *find_global_type_in_mod(const char *mod, const char *name) {
  int mi, i;
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    if (!seq(m->name, mod)) continue;
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_GLOBAL && seq(d->sval, name)) return d->tname;
    }
  }
  return "";
}

static const char *find_global(const char *name, int *found) {
  int mi, i;
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_GLOBAL && seq(d->sval, name)) {
        *found = 1;
        return pg_str_cat(pg_str_cat("g_", m->name), pg_str_cat("_", name));
      }
    }
  }
  *found = 0;
  return "";
}

static int is_os_module_name(const char *name) {
  int mi, i;
  if (seq(name, "os")) return 1;
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_IMPORT && seq(d->sval, name)) return 1;
    }
  }
  return 0;
}

static const char *check_expr(Node *e, const char *hint);

static const char *arith_result(const char *a, const char *b, int line) {
  if (seq(a, "float") || seq(b, "float")) {
    if ((seq(a, "float") || seq(a, "int")) && (seq(b, "float") || seq(b, "int")))
      return "float";
  }
  if (seq(a, "int") && seq(b, "int")) return "int";
  if (seq(a, "float") && seq(b, "float")) return "float";
  die_at(line, "arithmetic on non-numeric operands");
  return "int";
}

/* 内置 os 函数表 */
static const char *builtin_os_ret(const char *name) {
  if (seq(name, "print")) return "void";
  if (seq(name, "write")) return "void";
  if (seq(name, "eprint")) return "void";
  if (seq(name, "readFile")) return "string";
  if (seq(name, "writeFile")) return "bool";
  if (seq(name, "exists")) return "bool";
  if (seq(name, "run")) return "int";
  if (seq(name, "argc")) return "int";
  if (seq(name, "arg")) return "string";
  if (seq(name, "exit")) return "void";
  if (seq(name, "str")) return "string";
  if (seq(name, "int")) return "int";
  if (seq(name, "float")) return "float";
  if (seq(name, "now")) return "int";
  if (seq(name, "sb")) return "sb";
  if (seq(name, "writeBytes")) return "bool";
  if (seq(name, "byteLen")) return "int";
  /* 网络（原生后端实现，这里只登记返回类型，与 pgc.pg 保持一致） */
  if (seq(name, "socket")) return "int";
  if (seq(name, "connect")) return "int";
  if (seq(name, "send")) return "int";
  if (seq(name, "recv")) return "int";
  if (seq(name, "recvbuf")) return "string";
  if (seq(name, "close")) return "void";
  /* TLS / HTTPS 补充的原语 */
  if (seq(name, "recvByte")) return "int";
  if (seq(name, "getHostByName")) return "int";
  if (seq(name, "connectIP")) return "int";
  if (seq(name, "sendBytes")) return "int";
  if (seq(name, "poll")) return "int";
  if (seq(name, "rand")) return "int";
  if (seq(name, "time")) return "int";
  if (seq(name, "socketU")) return "int";
  if (seq(name, "sendto")) return "int";
  return "";
}

/* 方法表：返回 "" 表示该类型没有这个方法 */
static const char *method_ret(const char *recv, const char *m) {
  if (is_array_type(recv)) {
    const char *el = array_elem(recv);
    if (seq(m, "len")) return "int";
    if (seq(m, "push")) return "void";
    if (seq(m, "get")) return el;
    if (seq(m, "set")) return "void";
    if (seq(m, "truncate")) return "void";
    if (seq(m, "join")) return "string";
    return "";
  }
  if (seq(recv, "string")) {
    if (seq(m, "len")) return "int";
    if (seq(m, "at")) return "int";
    if (seq(m, "sub")) return "string";
    if (seq(m, "cat")) return "string";
    if (seq(m, "eq")) return "bool";
    if (seq(m, "indexOf")) return "int";
    if (seq(m, "contains")) return "bool";
    if (seq(m, "toInt")) return "int";
    if (seq(m, "toFloat")) return "float";
    if (seq(m, "upper")) return "string";
    if (seq(m, "trim")) return "string";
    if (seq(m, "startsWith")) return "bool";
    if (seq(m, "replaceAll")) return "string";
    return "";
  }
  if (seq(recv, "int")) {
    if (seq(m, "str")) return "string";
    if (seq(m, "float")) return "float";
    return "";
  }
  if (seq(recv, "float")) {
    if (seq(m, "str")) return "string";
    if (seq(m, "int")) return "int";
    return "";
  }
  if (seq(recv, "bool")) {
    if (seq(m, "str")) return "string";
    return "";
  }
  if (seq(recv, "sb")) {
    if (seq(m, "push")) return "void";
    if (seq(m, "pushInt")) return "void";
    if (seq(m, "pushFloat")) return "void";
    if (seq(m, "pushChar")) return "void";
    if (seq(m, "str")) return "string";
    if (seq(m, "len")) return "int";
    if (seq(m, "clear")) return "void";
    if (seq(m, "at")) return "int";
    if (seq(m, "set")) return "void";
    return "";
  }
  return "";
}

static const char *check_expr(Node *e, const char *hint) {
  if (!e) die("internal: null expression");

  switch (e->kind) {
  case N_INT:
    e->tname = "int";
    return e->tname;
  case N_FLOAT:
    e->tname = "float";
    return e->tname;
  case N_STR:
    e->tname = "string";
    return e->tname;
  case N_BOOL:
    e->tname = "bool";
    return e->tname;
  case N_TYPENAME:
    e->tname = pg_str_cat("type:", e->sval);
    return e->tname;

  case N_IDENT: {
    int si = scope_find(e->sval);
    int found = 0;
    if (si >= 0) {
      e->tname = pg_svec_get(sc->types, si);
      e->csym = pg_str_cat("v_", e->sval);
      return e->tname;
    }
    {
      const char *g = find_global(e->sval, &found);
      if (found) {
        e->tname = "";
        e->csym = g;
        /* 全局的类型在 emit 时才需要，这里从声明里取 */
        {
          int mi, i;
          for (mi = 0; mi < pg_gvec_len(mods); mi++) {
            Mod *m = (Mod *)pg_gvec_get(mods, mi);
            for (i = 0; i < nkids(m->ast); i++) {
              Node *d = kid(m->ast, i);
              if (d->kind == N_GLOBAL && seq(d->sval, e->sval)) e->tname = d->tname;
            }
          }
        }
        return e->tname;
      }
    }
    if (seq(e->sval, "os") || is_os_module_name(e->sval)) {
      e->tname = "module";
      return e->tname;
    }
    {
      char buf[192];
      snprintf(buf, sizeof buf, "undefined variable '%s'", e->sval);
      die_at((int)e->line, buf);
    }
    return "";
  }

  case N_INDEX: {
    const char *bt = check_expr(kid(e, 0), (const char *)0);
    const char *it = check_expr(kid(e, 1), "int");
    if (!is_array_type(bt)) die_at((int)e->line, "indexing a non-array value");
    if (!seq(it, "int")) die_at((int)e->line, "array index must be int");
    e->tname = array_elem(bt);
    return e->tname;
  }

  case N_FIELDACC: {
    /* mod.Type：当类型名用 */
    if (kid(e, 0)->kind == N_IDENT && scope_find(kid(e, 0)->sval) < 0 &&
        find_struct(e->sval)) {
      e->tname = e->sval;
      return e->tname;
    }
    /* mod.GLOBAL：跨模块访问全局变量 */
    if (kid(e, 0)->kind == N_IDENT && scope_find(kid(e, 0)->sval) < 0 &&
        has_mod(kid(e, 0)->sval)) {
      const char *g = find_global_in_mod(kid(e, 0)->sval, e->sval);
      if (g) {
        e->tname = find_global_type_in_mod(kid(e, 0)->sval, e->sval);
        e->csym = g;
        return e->tname;
      }
    }
    {
      const char *bt = check_expr(kid(e, 0), (const char *)0);
      StructSig *s = find_struct(bt);
      int i;
      if (!s) {
        char buf[192];
        snprintf(buf, sizeof buf,
                 "field access '.%s' on non-struct type '%s'", e->sval, bt);
        die_at((int)e->line, buf);
      }
      for (i = 0; i < pg_svec_len(s->fnames); i++)
        if (seq(pg_svec_get(s->fnames, i), e->sval)) {
          e->tname = pg_svec_get(s->ftypes, i);
          return e->tname;
        }
      {
        char buf[192];
        snprintf(buf, sizeof buf, "struct '%s' has no field '%s'", bt, e->sval);
        die_at((int)e->line, buf);
      }
    }
    return "";
  }

  case N_UN: {
    const char *t = check_expr(kid(e, 0), (const char *)0);
    if (seq(e->sval, "!")) {
      e->tname = "bool";
      return e->tname;
    }
    if (!seq(t, "int") && !seq(t, "float")) die_at((int)e->line, "unary '-' needs a number");
    e->tname = t;
    return e->tname;
  }

  case N_BIN: {
    const char *lt = check_expr(kid(e, 0), (const char *)0);
    const char *rt = check_expr(kid(e, 1), (const char *)0);
    const char *op = e->sval;
    if (seq(op, "+")) {
      if (seq(lt, "string") || seq(rt, "string")) {
        e->tname = "string";
        return e->tname;
      }
      e->tname = arith_result(lt, rt, (int)e->line);
      return e->tname;
    }
    if (seq(op, "==") || seq(op, "!=") || seq(op, "<") || seq(op, "<=") ||
        seq(op, ">") || seq(op, ">=") || seq(op, "&&") || seq(op, "||")) {
      if (seq(lt, "string") && seq(rt, "string") && !seq(op, "==") && !seq(op, "!="))
        die_at((int)e->line, "string only supports == and !=");
      e->tname = "bool";
      return e->tname;
    }
    if (seq(op, "&") || seq(op, "|") || seq(op, "^") || seq(op, "<<") || seq(op, ">>") ||
        seq(op, ">>>")) {
      if ((!seq(lt, "int") && !seq(lt, "bool")) || (!seq(rt, "int") && !seq(rt, "bool")))
        die_at((int)e->line, "bitwise operators need int operands");
      e->tname = "int";
      return e->tname;
    }
    e->tname = arith_result(lt, rt, (int)e->line);
    return e->tname;
  }

  case N_ARRLIT: {
    int i;
    const char *el = "";
    if (nkids(e) == 0) {
      if (!hint || !is_array_type(hint)) die_at((int)e->line, "empty array literal needs a type context");
      e->tname = hint;
      return e->tname;
    }
    for (i = 0; i < nkids(e); i++) {
      const char *t = check_expr(kid(e, i), hint && is_array_type(hint) ? array_elem(hint) : (const char *)0);
      if (i == 0)
        el = t;
      else if (!seq(t, el)) {
        if (seq(t, "int") && seq(el, "float"))
          continue;
        if (seq(t, "float") && seq(el, "int")) {
          el = "float";
          continue;
        }
        die_at((int)e->line, "array literal elements must share one type");
      }
    }
    e->tname = array_of(el);
    return e->tname;
  }

  case N_CALL: {
    Node *callee = kid(e, 0);
    int argc = nkids(e) - 1;
    int i;

    /* 结构体构造 */
    if (callee->kind == N_IDENT) {
      StructSig *ss = find_struct(callee->sval);
      if (ss) {
        if (argc != pg_svec_len(ss->fnames))
          die_at((int)e->line, "struct constructor arity mismatch");
        for (i = 0; i < argc; i++) {
          const char *at = check_expr(kid(e, i + 1), pg_svec_get(ss->ftypes, i));
          if (is_array_type(pg_svec_get(ss->ftypes, i)) && !seq(at, pg_svec_get(ss->ftypes, i)))
            die_at((int)e->line, "struct field type mismatch");
        }
        e->tname = ss->name;
        e->csym = pg_str_cat("mk_", ss->name);
        return e->tname;
      }
      {
        FnSig *f = find_fn(cur_mod, callee->sval);
        if (!f) {
          char buf[192];
          snprintf(buf, sizeof buf,
                   "unknown function '%s' (type or 'module.name')", callee->sval);
          die_at((int)e->line, buf);
        }
        if (argc != pg_svec_len(f->ptypes))
          die_at((int)e->line, "argument count mismatch");
        for (i = 0; i < argc; i++) check_expr(kid(e, i + 1), pg_svec_get(f->ptypes, i));
        e->tname = f->ret;
        e->csym = pg_str_cat(pg_str_cat("m_", f->mod), pg_str_cat("_", f->name));
        return e->tname;
      }
    }

    /* Type.new() / mod.Type.new() */
    if (callee->kind == N_FIELDACC && seq(callee->sval, "new")) {
      Node *base = kid(callee, 0);
      StructSig *ss = (StructSig *)0;
      if (base->kind == N_IDENT && scope_find(base->sval) < 0)
        ss = find_struct(base->sval);
      else if (base->kind == N_FIELDACC && find_struct(base->sval))
        ss = find_struct(base->sval);
      if (ss) {
        if (argc != 0) die_at((int)e->line, "Type.new() takes no arguments");
        e->tname = ss->name;
        e->csym = pg_str_cat("zero_", ss->name);
        return e->tname;
      }
    }

    if (callee->kind == N_FIELDACC) {
      Node *base = kid(callee, 0);
      const char *mname = callee->sval;
      int is_local = (base->kind == N_IDENT && scope_find(base->sval) >= 0);

      /* os.xxx */
      if (base->kind == N_IDENT && !is_local && seq(base->sval, "os")) {
        const char *rt = builtin_os_ret(mname);
        if (!strlen(rt)) {
          char buf[192];
          snprintf(buf, sizeof buf, "os has no function '%s'", mname);
          die_at((int)e->line, buf);
        }
        for (i = 0; i < argc; i++) check_expr(kid(e, i + 1), (const char *)0);
        e->tname = rt;
        e->csym = pg_str_cat("os.", mname);
        return e->tname;
      }
      /* module.fn —— 只有当 base 确实是已知模块名时才在模块空间里找，
         否则落到下面的方法解析（否则局部变量名撞上模块名就会误判） */
      if (base->kind == N_IDENT && !is_local && has_mod(base->sval)) {
        FnSig *f = find_fn(base->sval, mname);
        if (f) {
          if (argc != pg_svec_len(f->ptypes))
            die_at((int)e->line, "argument count mismatch");
          for (i = 0; i < argc; i++) check_expr(kid(e, i + 1), pg_svec_get(f->ptypes, i));
          e->tname = f->ret;
          e->csym = pg_str_cat(pg_str_cat("m_", f->mod), pg_str_cat("_", f->name));
          return e->tname;
        }
        {
          char buf[224];
          snprintf(buf, sizeof buf, "module '%s' has no function '%s'", base->sval,
                   mname);
          die_at((int)e->line, buf);
        }
      }
      /* 方法 */
      {
        const char *bt = check_expr(base, (const char *)0);
        const char *rt = method_ret(bt, mname);
        if (!strlen(rt)) {
          char buf[224];
          snprintf(buf, sizeof buf, "type '%s' has no method '.%s'", bt, mname);
          die_at((int)e->line, buf);
        }
        e->tname = rt;
        e->csym = pg_str_cat(".", mname);
        if (seq(mname, "push") || seq(mname, "set")) {
          for (i = 0; i < argc; i++) check_expr(kid(e, i + 1), (const char *)0);
        } else {
          for (i = 0; i < argc; i++) check_expr(kid(e, i + 1), (const char *)0);
        }
        return e->tname;
      }
    }
    die_at((int)e->line, "unsupported call form");
  } break;

  default:
    die_at((int)e->line, "unsupported expression kind");
  }
  return "";
}

/* ===================================================================== */
/* 6. 代码生成                                                           */
/* ===================================================================== */
static PgSb *OUT = (PgSb *)0;
static int ind = 0;

static void E(const char *s) { pg_sb_push_str(OUT, s); }
static void EN(long long v) { pg_sb_push_int(OUT, v); }

static void Ef(const char *fmt, ...) {
  va_list ap;
  int need;
  char *buf;
  va_start(ap, fmt);
  need = vsnprintf((char *)0, 0, fmt, ap);
  va_end(ap);
  if (need < 0) return;
  buf = (char *)pg_alloc(need + 1);
  va_start(ap, fmt);
  vsnprintf(buf, (size_t)need + 1, fmt, ap);
  va_end(ap);
  E(buf);
}

static void NL(void) {
  int i;
  E("\n");
  for (i = 0; i < ind; i++) E("  ");
}

static void emit_c_string(const char *s) {
  int i;
  int n = (int)strlen(s);
  E("\"");
  for (i = 0; i < n; i++) {
    int c = (unsigned char)s[i];
    if (c == '"')
      E("\\\"");
    else if (c == '\\')
      E("\\\\");
    else if (c == '\n')
      E("\\n");
    else if (c == '\t')
      E("\\t");
    else if (c == '\r')
      E("\\r");
    else if (c < 32 || c > 126) {
      E("\\x");
      E(pg_str_sub("0123456789abcdef", (c >> 4) & 15, ((c >> 4) & 15) + 1));
      E(pg_str_sub("0123456789abcdef", c & 15, (c & 15) + 1));
      E("\"\"");
    } else {
      E(pg_str_sub(s, i, i + 1));
    }
  }
  E("\"");
}

static void emit_float(double v) {
  char buf[80];
  int i;
  int seen = 0;
  snprintf(buf, sizeof buf, "%.17g", v);
  for (i = 0; buf[i]; i++)
    if (buf[i] == '.' || buf[i] == 'e' || buf[i] == 'E') seen = 1;
  E(buf);
  if (!seen) E(".0");
}

static int is_plain_scalar(const char *t) {
  return seq(t, "int") || seq(t, "float") || seq(t, "string") || seq(t, "bool");
}

static void gen_expr(Node *e);

/* 把表达式转成 string 表达式 */
static void gen_to_str(Node *e) {
  const char *t = e->tname;
  if (seq(t, "string")) {
    gen_expr(e);
    return;
  }
  if (seq(t, "int")) {
    E("pg_int_str(");
    gen_expr(e);
    E(")");
    return;
  }
  if (seq(t, "float")) {
    E("pg_float_str(");
    gen_expr(e);
    E(")");
    return;
  }
  if (seq(t, "bool")) {
    E("(");
    gen_expr(e);
    E(" ? \"true\" : \"false\")");
    return;
  }
  E("(pg_str_dup(\"<obj>\"))");
}

static void gen_os_call(Node *e, const char *fn) {
  int argc = nkids(e) - 1;
  if (seq(fn, "print")) {
    const char *t = kid(e, 1)->tname;
    if (seq(t, "int"))
      E("pg_print_int(");
    else if (seq(t, "float"))
      E("pg_print_float(");
    else if (seq(t, "bool"))
      E("pg_print_bool(");
    else
      E("pg_print_str(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "printInt")) {
    E("pg_print_int(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "printChar")) {
    E("pg_print_char(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "write")) {
    E("pg_write_str(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "eprint")) {
    if (seq(kid(e, 1)->tname, "int")) {
      E("pg_eprint_int(");
      gen_expr(kid(e, 1));
      E(")");
    } else {
      E("pg_eprint_str(");
      gen_to_str(kid(e, 1));
      E(")");
    }
    return;
  }
  if (seq(fn, "readFile")) {
    E("pg_read_file(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "writeFile")) {
    E("pg_write_file(");
    gen_expr(kid(e, 1));
    E(", ");
    gen_expr(kid(e, 2));
    E(")");
    return;
  }
  if (seq(fn, "exists")) {
    E("pg_file_exists(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "run")) {
    E("pg_run(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "argc")) {
    E("pg_os_argc()");
    return;
  }
  if (seq(fn, "arg")) {
    E("pg_os_arg(");
    gen_expr(kid(e, 1));
    E(")");
    return;
  }
  if (seq(fn, "exit")) {
    E("exit((int)(");
    gen_expr(kid(e, 1));
    E("))");
    return;
  }
  if (seq(fn, "str")) {
    gen_to_str(kid(e, 1));
    return;
  }
  if (seq(fn, "int")) {
    if (seq(kid(e, 1)->tname, "string")) {
      E("pg_to_int(");
      gen_expr(kid(e, 1));
      E(")");
    } else {
      E("((long long)(");
      gen_expr(kid(e, 1));
      E("))");
    }
    return;
  }
  if (seq(fn, "float")) {
    if (seq(kid(e, 1)->tname, "string")) {
      E("pg_to_float(");
      gen_expr(kid(e, 1));
      E(")");
    } else {
      E("((double)(");
      gen_expr(kid(e, 1));
      E("))");
    }
    return;
  }
  if (seq(fn, "now")) {
    E("((long long)time((time_t*)0))");
    return;
  }
  if (seq(fn, "sb")) {
    E("pg_sb_new()");
    return;
  }
  if (seq(fn, "writeBytes")) {
    E("pg_write_bytes(");
    gen_expr(kid(e, 1));
    E(", ");
    gen_expr(kid(e, 2));
    E(")");
    return;
  }
  (void)argc;
  Ef("/* unsupported os.%s */ 0", fn);
}

static void gen_method(Node *e, Node *recv, const char *m) {
  const char *rt = recv->tname;

  if (is_array_type(rt)) {
    const char *el = array_elem(rt);
    if (seq(m, "len")) {
      E(vec_len_fn(rt));
      E("(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "push")) {
      E(vec_push_fn(rt));
      E("(");
      gen_expr(recv);
      E(", ");
      if (vec_elem_needs_cast(rt)) E("(void *)");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "set")) {
      E(vec_set_fn(rt));
      E("(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(", ");
      if (vec_elem_needs_cast(rt)) E("(void *)");
      gen_expr(kid(e, 2));
      E(")");
      return;
    }
    if (seq(m, "get")) {
      if (vec_elem_needs_cast(rt)) {
        E("((");
        E(c_type(el));
        E(")");
      }
      E(vec_get_fn(rt));
      E("(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      if (vec_elem_needs_cast(rt)) E(")");
      return;
    }
    if (seq(m, "truncate")) {
      const char *el2 = array_elem(rt);
      if (seq(el2, "int"))
        E("pg_ivec_truncate(");
      else if (seq(el2, "float"))
        E("pg_fvec_truncate(");
      else if (seq(el2, "string"))
        E("pg_svec_truncate(");
      else
        E("pg_gvec_truncate(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }    if (seq(m, "join")) {
      Ef("/*%s.join not implemented*/", "array");
      E("\"\"");
      return;
    }
  }
  if (seq(rt, "string")) {
    if (seq(m, "len")) {
      E("pg_str_len(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "at")) {
      E("pg_str_char(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "sub")) {
      E("pg_str_sub(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(", ");
      gen_expr(kid(e, 2));
      E(")");
      return;
    }
    if (seq(m, "cat")) {
      E("pg_str_cat(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "eq")) {
      E("pg_str_eq(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "indexOf")) {
      E("pg_str_index_of(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "contains")) {
      E("(pg_str_index_of(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(") >= 0)");
      return;
    }
    if (seq(m, "toInt")) {
      E("pg_to_int(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "toFloat")) {
      E("pg_to_float(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "upper")) {
      E("pg_str_upper(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "trim")) {
      E("pg_str_trim(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "startsWith")) {
      E("pg_str_starts_with(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "replaceAll")) {
      E("pg_str_replace_all(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(", ");
      gen_expr(kid(e, 2));
      E(")");
      return;
    }
  }
  if (seq(rt, "int") && seq(m, "str")) {
    E("pg_int_str(");
    gen_expr(recv);
    E(")");
    return;
  }
  if (seq(rt, "int") && seq(m, "float")) {
    E("((double)(");
    gen_expr(recv);
    E("))");
    return;
  }
  if (seq(rt, "float") && seq(m, "str")) {
    E("pg_float_str(");
    gen_expr(recv);
    E(")");
    return;
  }
  if (seq(rt, "float") && seq(m, "int")) {
    E("((long long)(");
    gen_expr(recv);
    E("))");
    return;
  }
  if (seq(rt, "bool") && seq(m, "str")) {
    E("(");
    gen_expr(recv);
    E(" ? \"true\" : \"false\")");
    return;
  }
  if (seq(rt, "sb")) {
    if (seq(m, "push")) {
      E("pg_sb_push_str(");
      gen_expr(recv);
      E(", ");
      gen_to_str(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "pushInt")) {
      E("pg_sb_push_int(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "pushFloat")) {
      E("pg_sb_push_float(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "pushChar")) {
      E("pg_sb_push_char(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "str")) {
      E("pg_sb_copy_str(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "len")) {
      E("pg_sb_len(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "clear")) {
      E("pg_sb_clear(");
      gen_expr(recv);
      E(")");
      return;
    }
    if (seq(m, "at")) {
      E("pg_sb_get(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(m, "set")) {
      E("pg_sb_set(");
      gen_expr(recv);
      E(", ");
      gen_expr(kid(e, 1));
      E(", ");
      gen_expr(kid(e, 2));
      E(")");
      return;
    }
  }
  Ef("/* unsupported method .%s on %s */ 0", m, rt);
}

/* 整数字面量的高 32 位（与 pgc.pg 的 lit_hi 逐条对应）。
   这里只用它判断常量是否 >= 2^63。 */
static int lit_is_hex(const char *s) {
  return strlen(s) >= 3 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X');
}

static long long lit_hex32(const char *s, int a, int b) {
  unsigned long long v = 0;
  int i;
  for (i = a; i < b; i++) {
    int d = (unsigned char)s[i];
    if (d >= 97)
      d = d - 97 + 10;
    else if (d >= 65)
      d = d - 65 + 10;
    else
      d = d - 48;
    v = (v * 16 + (unsigned long long)d) & 0xFFFFFFFFULL;
  }
  return (long long)v;
}

static long long lit_hi(const char *s) {
  int n = (int)strlen(s), e, a, i, r, carry;
  unsigned long long h;
  int ds[80];
  if (n > 80) return 0;
  if (lit_is_hex(s)) {
    e = n - 8;
    if (e < 2) return 0;
    a = e - 8;
    if (a < 2) a = 2;
    return lit_hex32(s, a, e);
  }
  /* 十进制：对串做 32 次「除以 2」，剩下的就是高 32 位 */
  for (i = 0; i < n; i++) ds[i] = s[i] - '0';
  for (r = 0; r < 32; r++) {
    carry = 0;
    for (i = 0; i < n; i++) {
      int cur = carry * 10 + ds[i];
      ds[i] = cur / 2;
      carry = cur % 2;
    }
  }
  h = 0;
  for (i = 0; i < n; i++) h = (h * 10 + (unsigned long long)ds[i]) & 0xFFFFFFFFULL;
  return (long long)h;
}

static void gen_expr(Node *e) {
  switch (e->kind) {
  case N_INT:
    /* >= 2^63 的常量：ival 不可靠（十进制经 atoll 会饱和成 LLONG_MAX，
       十六进制的累乘是有符号溢出）。改用无符号字面量再转回有符号，
       值按 2^64 取模，与原生后端一致。 */
    if ((lit_hi(e->sval) & 0x80000000LL) != 0) {
      E("((long long)");
      E(e->sval);
      E("ULL)");
      return;
    }
    EN(e->ival);
    E("LL");
    return;
  case N_FLOAT:
    emit_float(e->fval);
    return;
  case N_STR:
    emit_c_string(e->sval);
    return;
  case N_BOOL:
    E(e->ival ? "1" : "0");
    return;
  case N_IDENT:
    E(e->csym);
    return;
  case N_TYPENAME:
    if (seq(e->sval, "int"))
      E("0LL");
    else if (seq(e->sval, "float"))
      E("0.0");
    else if (seq(e->sval, "string"))
      E("\"\"");
    else if (seq(e->sval, "bool"))
      E("0");
    else if (seq(e->sval, "sb"))
      E("pg_sb_new()");
    else
      E("((void)0)");
    return;

  case N_INDEX: {
    const char *bt = kid(e, 0)->tname;
    int cast = vec_elem_needs_cast(bt);
    if (cast) {
      E("((");
      E(c_type(array_elem(bt)));
      E(")");
    }
    E(vec_get_fn(bt));
    E("(");
    gen_expr(kid(e, 0));
    E(", ");
    gen_expr(kid(e, 1));
    E(")");
    if (cast) E(")");
    return;
  }

  case N_FIELDACC:
    E("(");
    gen_expr(kid(e, 0));
    E(")");
    E("->");
    E(e->sval);
    return;

  case N_UN:
    if (seq(e->sval, "!")) {
      E("(!(");
      gen_expr(kid(e, 0));
      E("))");
    } else {
      E("(-(");
      gen_expr(kid(e, 0));
      E("))");
    }
    return;

  case N_BIN: {
    const char *op = e->sval;
    if (seq(op, ">>>")) {
      /* 逻辑右移：转成无符号再移，高位补 0 */
      E("((unsigned long long)(");
      gen_expr(kid(e, 0));
      E(") >> ");
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(op, "&") || seq(op, "|") || seq(op, "^") || seq(op, "<<") || seq(op, ">>")) {
      E("(");
      gen_expr(kid(e, 0));
      E(op);
      gen_expr(kid(e, 1));
      E(")");
      return;
    }
    if (seq(op, "+") && seq(e->tname, "string")) {
      E("pg_str_cat(");
      gen_to_str(kid(e, 0));
      E(", ");
      gen_to_str(kid(e, 1));
      E(")");
      return;
    }
    if (seq(op, "==") || seq(op, "!=")) {
      if (seq(kid(e, 0)->tname, "string") && seq(kid(e, 1)->tname, "string")) {
        if (seq(op, "!=")) E("(!");
        E("pg_str_eq(");
        gen_expr(kid(e, 0));
        E(", ");
        gen_expr(kid(e, 1));
        E(")");
        if (seq(op, "!=")) E(")");
        return;
      }
    }
    E("(");
    gen_expr(kid(e, 0));
    E(op);
    gen_expr(kid(e, 1));
    E(")");
    return;
  }

  case N_CALL: {
    Node *callee = kid(e, 0);
    int i;
    if (!e->csym[0]) die("internal: unresolved call");
    if (seq(e->csym, "os.print") || seq(e->csym, "os.write") ||
        seq(e->csym, "os.eprint") || seq(e->csym, "os.readFile") ||
        seq(e->csym, "os.writeFile") || seq(e->csym, "os.exists") ||
        seq(e->csym, "os.run") || seq(e->csym, "os.argc") ||
        seq(e->csym, "os.arg") || seq(e->csym, "os.exit") ||
        seq(e->csym, "os.str") || seq(e->csym, "os.int") ||
        seq(e->csym, "os.float") || seq(e->csym, "os.now") ||
        seq(e->csym, "os.sb") || seq(e->csym, "os.writeBytes") ||
        seq(e->csym, "os.printInt") || seq(e->csym, "os.printChar")) {
      gen_os_call(e, e->csym + 3);
      return;
    }
    if (e->csym[0] == '.') {
      gen_method(e, kid(callee, 0), e->csym + 1);
      return;
    }
    if (strlen(e->csym) > 5 && seq(pg_str_sub(e->csym, 0, 5), "zero_")) {
      E(e->csym);
      E("()");
      return;
    }
    E(e->csym);
    E("(");
    for (i = 0; i < nkids(e) - 1; i++) {
      if (i) E(", ");
      gen_expr(kid(e, i + 1));
    }
    E(")");
    return;
  }

  default:
    Ef("/* gen_expr: unhandled kind %d */0", (int)e->kind);
  }
}

/* 语句 */
static void gen_stmt(Node *s);
static void gen_block_body(Node *b);

static void gen_block_body(Node *b) {
  int i;
  for (i = 0; i < nkids(b); i++) gen_stmt(kid(b, i));
}

static void check_stmt(Node *s);
static void check_block(Node *b);

/* 声明（checker）：把变量加进作用域 */
static void check_decl(Node *n) {
  const char *t = n->tname;
  if (nkids(n)) {
    const char *it = check_expr(kid(n, 0), strlen(t) ? t : (const char *)0);
    if (!strlen(t)) t = it;
    else if (is_array_type(t) && !seq(it, t)) {
      if (kid(n, 0)->kind != N_ARRLIT) {
        char buf[224];
        snprintf(buf, sizeof buf, "cannot initialise '%s' with '%s'", t, it);
        die_at((int)n->line, buf);
      }
    } else if (!is_array_type(t) && !seq(it, t)) {
      if (!(seq(t, "float") && seq(it, "int")) && !(seq(t, "string") && seq(it, "int"))) {
        char buf[224];
        snprintf(buf, sizeof buf, "cannot initialise '%s' with '%s'", t, it);
        die_at((int)n->line, buf);
      }
    }
  } else {
    if (!strlen(t)) die_at((int)n->line, "declaration needs a type or an initialiser");
  }
  n->tname = t;
  scope_add(n->sval, t, (int)n->ival, (int)n->line);
}

static void check_block(Node *b) {
  int i;
  int mark = scope_mark();
  for (i = 0; i < nkids(b); i++) check_stmt(kid(b, i));
  scope_restore(mark);
}

static void check_stmt(Node *s) {
  switch (s->kind) {
  case N_LET:
    check_decl(s);
    return;
  case N_EXPRSTMT:
    check_expr(kid(s, 0), (const char *)0);
    return;
  case N_ASSIGN: {
    Node *lhs = kid(s, 0);
    const char *lt;
    if (lhs->kind == N_IDENT) {
      lt = check_expr(lhs, (const char *)0);
      {
        int si = scope_find(lhs->sval);
        if (si >= 0 && !pg_ivec_get(sc->mut, si)) {
          char buf[192];
          snprintf(buf, sizeof buf, "'%s' is a 'let' binding and cannot be assigned",
                   lhs->sval);
          die_at((int)s->line, buf);
        }
      }
    } else if (lhs->kind == N_FIELDACC) {
      lt = check_expr(lhs, (const char *)0);
    } else if (lhs->kind == N_INDEX) {
      lt = check_expr(lhs, (const char *)0);
    } else {
      die_at((int)s->line, "assignment target must be a variable, field or element");
      return;
    }
    if (!seq(s->sval, "=") && !seq(s->sval, "++") && !seq(s->sval, "--")) {
      check_expr(kid(s, 1), lt);
    } else if (seq(s->sval, "=")) {
      const char *rt = check_expr(kid(s, 1), lt);
      if (!seq(lt, rt) && !(seq(lt, "float") && seq(rt, "int")) &&
          !(is_array_type(lt) && seq(lt, rt))) {
        char buf[224];
        snprintf(buf, sizeof buf, "type mismatch: '%s' = '%s'", lt, rt);
        die_at((int)s->line, buf);
      }
    }
    return;
  }
  case N_IF: {
    const char *ct = check_expr(kid(s, 0), "bool");
    if (!seq(ct, "bool") && !seq(ct, "int")) die_at((int)s->line, "if condition must be bool");
    check_block(kid(s, 1));
    if (nkids(s) > 2) {
      Node *els = kid(s, 2);
      if (els->kind == N_IF)
        check_stmt(els);
      else
        check_block(els);
    }
    return;
  }
  case N_WHILE: {
    const char *ct = check_expr(kid(s, 0), "bool");
    if (!seq(ct, "bool") && !seq(ct, "int")) die_at((int)s->line, "while condition must be bool");
    check_block(kid(s, 1));
    return;
  }
  case N_BREAK:
  case N_CONTINUE:
    return;
  case N_RET: {
    if (nkids(s)) {
      const char *t = check_expr(kid(s, 0), cur_ret);
      if (strlen(t) > 5 && seq(pg_str_sub(t, 0, 5), "type:")) {
        const char *base = t + 5;
        if (!seq(cur_ret, "void") && !seq(cur_ret, base))
          die_at((int)s->line, "return type mismatch");
        return;
      }
      if (!seq(cur_ret, "void") && !seq(t, cur_ret) &&
          !(seq(cur_ret, "float") && seq(t, "int")))
        die_at((int)s->line, "return type mismatch");
    } else if (!seq(cur_ret, "void")) {
      die_at((int)s->line, "missing return value");
    }
    return;
  }
  case N_BLOCK:
    check_block(s);
    return;
  default:
    die_at((int)s->line, "unsupported statement");
  }
}

/* --------------------------------------------------------------------- */
static void gen_decl(Node *n) {
  const char *t = n->tname;
  if (is_array_type(t) && nkids(n) && kid(n, 0)->kind == N_ARRLIT) {
    int i;
    Node *lit = kid(n, 0);
    NL();
    Ef("%s v_%s = %s();\n", c_type(t), n->sval, vec_new_fn(t));
    for (i = 0; i < nkids(lit); i++) {
      NL();
      Ef("%s(v_%s, ", vec_push_fn(t), n->sval);
      if (vec_elem_needs_cast(t)) E("(void *)");
      gen_expr(kid(lit, i));
      E(");\n");
    }
    return;
  }
  if (is_array_type(t) && nkids(n) && kid(n, 0)->kind == N_CALL) {
    NL();
    Ef("%s v_%s = ", c_type(t), n->sval);
    gen_expr(kid(n, 0));
    E(";\n");
    return;
  }
  if (nkids(n)) {
    NL();
    Ef("%s v_%s = ", c_type(t), n->sval);
    gen_expr(kid(n, 0));
    E(";\n");
    return;
  }
  NL();
  if (is_array_type(t))
    Ef("%s v_%s = %s();\n", c_type(t), n->sval, vec_new_fn(t));
  else if (seq(t, "string"))
    Ef("const char *v_%s = \"\";\n", n->sval);
  else if (seq(t, "float"))
    Ef("double v_%s = 0.0;\n", n->sval);
  else if (seq(t, "int"))
    Ef("long long v_%s = 0;\n", n->sval);
  else if (seq(t, "bool"))
    Ef("int v_%s = 0;\n", n->sval);
  else if (seq(t, "sb"))
    Ef("PgSb *v_%s = pg_sb_new();\n", n->sval);
  else
    Ef("%s v_%s = (%s)pg_alloc(sizeof(%s));\n", c_type(t), n->sval, c_type(t), t);
}

static void gen_if_chain(Node *s) {
  E("if (");
  gen_expr(kid(s, 0));
  E(") {\n");
  ind++;
  gen_block_body(kid(s, 1));
  ind--;
  NL();
  E("}");
  if (nkids(s) > 2) {
    Node *els = kid(s, 2);
    if (els->kind == N_IF) {
      E(" else ");
      gen_if_chain(els);
      return;
    }
    E(" else {\n");
    ind++;
    gen_block_body(els);
    ind--;
    NL();
    E("}");
  }
}

static void gen_stmt(Node *s) {
  switch (s->kind) {
  case N_LET:
    gen_decl(s);
    return;
  case N_ASSIGN: {
    Node *lhs = kid(s, 0);
    NL();
    if (lhs->kind == N_IDENT) {
      E(lhs->csym);
    } else if (lhs->kind == N_FIELDACC && strlen(lhs->csym)) {
      /* mod.GLOBAL 已被解析成全局符号，直接写 g_mod_name */
      E(lhs->csym);
      if (seq(s->sval, "=")) {
        E(" = ");
        gen_expr(kid(s, 1));
        E(";\n");
      } else if (seq(s->sval, "++")) {
        E("++;\n");
      } else if (seq(s->sval, "--")) {
        E("--;\n");
      } else {
        E(" ");
        E(s->sval);
        E(" ");
        gen_expr(kid(s, 1));
        E(";\n");
      }
      return;
    } else if (lhs->kind == N_FIELDACC) {
      E("(");
      gen_expr(kid(lhs, 0));
      E(")->");
      E(lhs->sval);
    } else if (lhs->kind == N_INDEX) {
      const char *bt = kid(lhs, 0)->tname;
      E(vec_set_fn(bt));
      E("(");
      gen_expr(kid(lhs, 0));
      E(", ");
      gen_expr(kid(lhs, 1));
      E(", ");
      if (vec_elem_needs_cast(bt)) E("(void *)");
      if (seq(s->sval, "=")) {
        gen_expr(kid(s, 1));
      } else if (seq(s->sval, "++") || seq(s->sval, "--")) {
        const char *g = vec_get_fn(bt);
        E("(");
        E(g);
        E("(");
        gen_expr(kid(lhs, 0));
        E(", ");
        gen_expr(kid(lhs, 1));
        E(")");
        E(seq(s->sval, "++") ? " + 1)" : " - 1)");
      } else {
        const char *g = vec_get_fn(bt);
        E("(");
        E(g);
        E("(");
        gen_expr(kid(lhs, 0));
        E(", ");
        gen_expr(kid(lhs, 1));
        E(") ");
        E(pg_str_sub(s->sval, 0, 1));
        E(" ");
        gen_expr(kid(s, 1));
        E(")");
      }
      E(");\n");
      return;
    }
    if (seq(s->sval, "=")) {
      E(" = ");
      gen_expr(kid(s, 1));
      E(";\n");
    } else if (seq(s->sval, "++") || seq(s->sval, "--")) {
      E(seq(s->sval, "++") ? "++;\n" : "--;\n");
    } else {
      E(" ");
      E(s->sval);
      E(" ");
      gen_expr(kid(s, 1));
      E(";\n");
    }
    return;
  }
  case N_EXPRSTMT:
    NL();
    gen_expr(kid(s, 0));
    E(";\n");
    return;
  case N_IF:
    NL();
    gen_if_chain(s);
    E("\n");
    return;
  case N_WHILE:
    NL();
    E("while (");
    gen_expr(kid(s, 0));
    E(") {\n");
    ind++;
    gen_block_body(kid(s, 1));
    ind--;
    NL();
    E("}\n");
    return;
  case N_BREAK:
    NL();
    E("break;\n");
    return;
  case N_CONTINUE:
    NL();
    E("continue;\n");
    return;
  case N_RET:
    NL();
    if (nkids(s)) {
      if (seq(cur_ret, "void")) {
        E("return;\n");
      } else {
        E("return ");
        gen_expr(kid(s, 0));
        E(";\n");
      }
    } else {
      E("return;\n");
    }
    return;
  case N_BLOCK:
    NL();
    E("{\n");
    ind++;
    gen_block_body(s);
    ind--;
    NL();
    E("}\n");
    return;
  default:
    die_at((int)s->line, "unsupported statement in codegen");
  }
}

/* ===================================================================== */
/* 7. 模块加载                                                           */
/* ===================================================================== */
static PgSVec *include_dirs = (PgSVec *)0;
static PgSVec *loaded = (PgSVec *)0;

static const char *dirname_of(const char *path) {
  int i;
  int n = (int)strlen(path);
  for (i = n - 1; i >= 0; i--)
    if (path[i] == '/' || path[i] == '\\') return pg_str_sub(path, 0, i);
  return ".";
}

static const char *strip_ext(const char *path) {
  int i;
  int n = (int)strlen(path);
  int slash = 0;
  for (i = 0; i < n; i++)
    if (path[i] == '/' || path[i] == '\\') slash = i + 1;
  for (i = n - 1; i >= slash; i--)
    if (path[i] == '.') return pg_str_sub(path, slash, i);
  return pg_str_sub(path, slash, n);
}

static const char *resolve_import(const char *from_file, const char *name) {
  PgGVec *dirs = pg_gvec_new();
  int i;
  pg_gvec_push(dirs, (void *)dirname_of(from_file));
  for (i = 0; i < pg_svec_len(include_dirs); i++)
    pg_gvec_push(dirs, (void *)pg_svec_get(include_dirs, i));
  for (i = 0; i < pg_gvec_len(dirs); i++) {
    const char *d = (const char *)pg_gvec_get(dirs, i);
    const char *path = pg_str_cat(pg_str_cat(d, "/"), pg_str_cat(name, ".pg"));
    if (pg_file_exists(path)) return path;
  }
  {
    char buf[320];
    snprintf(buf, sizeof buf, "cannot find module '%s' (looked for %s.pg)", name, name);
    die(buf);
  }
  return "";
}

static Mod *find_mod(const char *name) {
  int i;
  for (i = 0; i < pg_gvec_len(mods); i++) {
    Mod *m = (Mod *)pg_gvec_get(mods, i);
    if (seq(m->name, name)) return m;
  }
  return (Mod *)0;
}

static void load_module(const char *path) {
  int i;
  const char *src;
  Node *m;
  const char *base;
  int ntoks_before;

  for (i = 0; i < pg_svec_len(loaded); i++)
    if (seq(pg_svec_get(loaded, i), path)) return;

  src = pg_read_file(path);
  if (!src || !strlen(src)) {
    char buf[320];
    snprintf(buf, sizeof buf, "cannot read source file '%s'", path);
    die(buf);
  }
  base = strip_ext(path);
  if (find_mod(base)) {
    /* 同名不同路径：以先加载者为准 */
  }
  pg_svec_push(loaded, path);

  ntoks_before = ntoks;
  cur_file = path;
  lex(src);
  p = ntoks_before;
  m = parse_module(base);
  (void)ntoks;

  /* 后序 DFS：先 import 更好的顺序是先加载依赖 */
  for (i = 0; i < nkids(m); i++) {
    Node *d = kid(m, i);
    if (d->kind == N_IMPORT) {
      if (seq(d->sval, "os")) continue;
      load_module(resolve_import(path, d->sval));
    }
  }

  {
    Mod *mm = (Mod *)pg_alloc(sizeof(Mod));
    mm->name = base;
    mm->ast = m;
    pg_gvec_push(mods, (void *)mm);
  }
  /* 登记签名 */
  for (i = 0; i < nkids(m); i++) {
    Node *d = kid(m, i);
    if (d->kind == N_FUNC) {
      FnSig *f = (FnSig *)pg_alloc(sizeof(FnSig));
      int j;
      f->mod = base;
      f->name = d->sval;
      f->ret = d->tname;
      f->ptypes = pg_svec_new();
      f->pnames = pg_svec_new();
      for (j = 0; j < nkids(d) - 1; j++) {
        pg_svec_push(f->ptypes, kid(d, j)->tname);
        pg_svec_push(f->pnames, kid(d, j)->sval);
      }
      if (find_fn(base, d->sval)) {
        char buf[224];
        snprintf(buf, sizeof buf, "duplicate function '%s.%s'", base, d->sval);
        die(buf);
      }
      pg_gvec_push(fns, (void *)f);
    }
    if (d->kind == N_STRUCT) {
      StructSig *st = (StructSig *)pg_alloc(sizeof(StructSig));
      int j;
      st->name = d->sval;
      st->fnames = pg_svec_new();
      st->ftypes = pg_svec_new();
      for (j = 0; j < nkids(d); j++) {
        pg_svec_push(st->fnames, kid(d, j)->sval);
        pg_svec_push(st->ftypes, kid(d, j)->tname);
      }
      if (find_struct(st->name)) {
        char buf[224];
        snprintf(buf, sizeof buf, "duplicate struct '%s'", st->name);
        die(buf);
      }
      pg_gvec_push(structs, (void *)st);
    }
  }
}

/* ===================================================================== */
/* 8. 输出                                                               */
/* ===================================================================== */
static void emit_struct_def(StructSig *s) {
  int i;
  Ef("struct %s {\n", s->name);
  ind++;
  for (i = 0; i < pg_svec_len(s->fnames); i++) {
    NL();
    Ef("%s %s;", c_type(pg_svec_get(s->ftypes, i)), pg_svec_get(s->fnames, i));
  }
  ind--;
  E("\n};\n");
  Ef("static %s *mk_%s(", s->name, s->name);
  if (pg_svec_len(s->fnames) == 0) {
    E("void");
  } else {
    for (i = 0; i < pg_svec_len(s->fnames); i++) {
      if (i) E(", ");
      Ef("%s v_%s", c_type(pg_svec_get(s->ftypes, i)), pg_svec_get(s->fnames, i));
    }
  }
  E(") {\n");
  ind++;
  NL();
  Ef("%s *p = (%s *)pg_alloc(sizeof(%s));\n", s->name, s->name, s->name);
  for (i = 0; i < pg_svec_len(s->fnames); i++) {
    NL();
    Ef("p->%s = v_%s;\n", pg_svec_get(s->fnames, i), pg_svec_get(s->fnames, i));
  }
  NL();
  E("return p;\n");
  ind--;
  E("}\n");

  /* 零值构造：Type.new() */
  Ef("static %s *zero_%s(void) {\n", s->name, s->name);
  ind++;
  NL();
  Ef("%s *p = (%s *)pg_alloc(sizeof(%s));\n", s->name, s->name, s->name);
  for (i = 0; i < pg_svec_len(s->fnames); i++) {
    const char *ft = pg_svec_get(s->ftypes, i);
    NL();
    if (is_array_type(ft))
      Ef("p->%s = %s();\n", pg_svec_get(s->fnames, i), vec_new_fn(ft));
    else if (seq(ft, "string"))
      Ef("p->%s = \"\";\n", pg_svec_get(s->fnames, i));
    else if (seq(ft, "float"))
      Ef("p->%s = 0.0;\n", pg_svec_get(s->fnames, i));
    else if (seq(ft, "int") || seq(ft, "bool"))
      Ef("p->%s = 0;\n", pg_svec_get(s->fnames, i));
    else if (seq(ft, "sb"))
      Ef("p->%s = pg_sb_new();\n", pg_svec_get(s->fnames, i));
    else
      Ef("p->%s = zero_%s();\n", pg_svec_get(s->fnames, i), ft);
  }
  NL();
  E("return p;\n");
  ind--;
  E("}\n");
}

static void emitProto(FnSig *f) {
  int i;
  E("static ");
  E(c_type(f->ret));
  Ef(" m_%s_%s(", f->mod, f->name);
  if (pg_svec_len(f->ptypes) == 0) E("void");
  for (i = 0; i < pg_svec_len(f->ptypes); i++) {
    if (i) E(", ");
    Ef("%s v_%s", c_type(pg_svec_get(f->ptypes, i)), pg_svec_get(f->pnames, i));
  }
  E(");\n");
}

static void emitFunc(Node *fn, const char *mod) {
  int i;
  FnSig *f = find_fn(mod, fn->sval);
  Node *body;

  cur_mod = mod;
  cur_ret = fn->tname;
  ind = 0;
  scope_push();

  /* 函数体先过一遍类型检查 */
  body = kid(fn, nkids(fn) - 1);
  for (i = 0; i < pg_svec_len(f->pnames); i++)
    scope_add(pg_svec_get(f->pnames, i), pg_svec_get(f->ptypes, i), 1, (int)fn->line);
  {
    int mark = scope_mark();
    int j;
    for (j = 0; j < nkids(body); j++) check_stmt(kid(body, j));
    scope_restore(mark);
  }

  E("static ");
  E(c_type(fn->tname));
  Ef(" m_%s_%s(", mod, fn->sval);
  if (pg_svec_len(f->ptypes) == 0) E("void");
  for (i = 0; i < pg_svec_len(f->ptypes); i++) {
    if (i) E(", ");
    Ef("%s v_%s", c_type(pg_svec_get(f->ptypes, i)), pg_svec_get(f->pnames, i));
  }
  E(") {\n");
  ind = 1;
  gen_block_body(body);
  ind = 0;
  E("}\n");
}

static void usage(void) {
  fprintf(stderr,
          "pg0 - PureG bootstrap compiler (C stage)\n"
          "usage: pg0 -o <out.c> [-I <dir>]... <entry.pg>\n");
  exit(2);
}

int main(int argc, char **argv) {
  const char *out_path = (const char *)0;
  const char *entry = (const char *)0;
  int i;
  int mi;
  Node *main_fn = (Node *)0;
  const char *main_mod = "";

  include_dirs = pg_svec_new();
  loaded = pg_svec_new();
  mods = pg_gvec_new();
  fns = pg_gvec_new();
  structs = pg_gvec_new();
  OUT = pg_sb_new();
  scope_push();

  for (i = 1; i < argc; i++) {
    if (seq(argv[i], "-o")) {
      if (++i >= argc) usage();
      out_path = argv[i];
    } else if (seq(argv[i], "-I")) {
      if (++i >= argc) usage();
      pg_svec_push(include_dirs, argv[i]);
    } else if (argv[i][0] == '-') {
      usage();
    } else if (!entry) {
      entry = argv[i];
    } else {
      usage();
    }
  }
  if (!entry || !out_path) usage();

  load_module(entry);

  E("/* generated by pg0 (PureG bootstrap stage-0, written in C) */\n");
  E("#include \"pg_runtime.h\"\n");
  E("#include <time.h>\n\n");

  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_STRUCT) Ef("typedef struct %s %s;\n", d->sval, d->sval);
    }
  }
  E("\n");
  /* 结构体构造器前向声明（zero_X 可能互相引用） */
  for (i = 0; i < pg_gvec_len(structs); i++) {
    StructSig *st = (StructSig *)pg_gvec_get(structs, i);
    Ef("static %s *zero_%s(void);\n", st->name, st->name);
  }
  E("\n");

  for (i = 0; i < pg_gvec_len(structs); i++)
    emit_struct_def((StructSig *)pg_gvec_get(structs, i));
  E("\n");

  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_FUNC) emitProto(find_fn(m->name, d->sval));
    }
  }
  E("\n");

  /* 全局变量 */
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_GLOBAL) {
        cur_mod = m->name;
        cur_ret = "void";
        Ef("static %s g_%s_%s;\n", c_type(d->tname), m->name, d->sval);
      }
    }
  }
  E("\n");

  /* 模块初始化 */
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    Ef("static void init_%s(void);\n", m->name);
  }
  E("\n");
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    Ef("static void init_%s(void) {\n", m->name);
    ind = 1;
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_GLOBAL) {
        cur_mod = m->name;
        cur_ret = "void";
        scope_push();
        if (nkids(d)) {
          const char *it = check_expr(kid(d, 0), d->tname);
          (void)it;
          NL();
          Ef("g_%s_%s = ", m->name, d->sval);
          gen_expr(kid(d, 0));
          E(";\n");
        } else if (is_array_type(d->tname)) {
          NL();
          Ef("g_%s_%s = %s();\n", m->name, d->sval, vec_new_fn(d->tname));
        }
        ind = 1;
      }
    }
    ind = 0;
    E("}\n");
  }
  E("\n");

  /* 函数体 */
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    for (i = 0; i < nkids(m->ast); i++) {
      Node *d = kid(m->ast, i);
      if (d->kind == N_FUNC) {
        if (seq(d->sval, "main")) {
          main_fn = d;
          main_mod = m->name;
        }
        emitFunc(d, m->name);
        E("\n");
      }
    }
  }

  if (!main_fn) die("no entry point: expected 'fn void main()'");
  E("int main(int argc, char **argv) {\n");
  E("  pg_argc = argc;\n");
  E("  pg_argv = argv;\n");
  for (mi = 0; mi < pg_gvec_len(mods); mi++) {
    Mod *m = (Mod *)pg_gvec_get(mods, mi);
    Ef("  init_%s();\n", m->name);
  }
  Ef("  m_%s_main();\n", main_mod);
  E("  return 0;\n");
  E("}\n");

  if (!pg_write_file(out_path, pg_sb_str(OUT))) {
    fprintf(stderr, "pg0: cannot write '%s'\n", out_path);
    return 1;
  }
  printf("pg0: %s -> %s  [%d modules, %d funcs, %d structs, %d bytes]\n", entry,
         out_path, pg_gvec_len(mods), pg_gvec_len(fns), pg_gvec_len(structs),
         pg_sb_len(OUT));
  return 0;
}
