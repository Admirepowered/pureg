# PureG 语言规范 v1.0

PureG 是一门静态类型、C 风格语法的小型系统语言。它的设计目的只有两个：
**能被 2000 行 C 编译**，以及 **能编译它自己**。

---

## 1. 词法

| 类别 | 形式 |
|---|---|
| 标识符 | `[A-Za-z_][A-Za-z0-9_]*` |
| 整数 | `[0-9]+`（十进制，64 位有符号） |
| 浮点 | `[0-9]+\.[0-9]+` / `[0-9]+[eE][+-]?[0-9]+` |
| 字符串 | `"..."`，支持转义 `\" \\ \n \t \r \0` |
| 注释 | `//` 行注释、`/* */` 块注释 |
| 关键字 | `import public fn let var if else while break continue return true false void int float string bool` |
| 运算符 | `+ - * / % = == != < <= > >= && \|\| ! . , ( ) { } [ ] [:] ++ -- += -=` |

`[:]` 是数组类型后缀，例如 `int[:]`。

---

## 2. 类型

```
int       64 位有符号整数
float     64 位双精度
string    不可变字节串
bool      布尔
void      无返回值
T[:]      动态数组，T 为元素类型
```

**纯函数语义**：所有值类型按值传递。数组是引用类型（共享同一份底层存储），
与 Java 一致，这是编译器实现中所需要的。

---

## 3. 模块与可见性

一个文件就是一个模块，文件名去掉 `.pg` 即模块名。
模块内的顶层 `fn` 需 `public` 才能被其它模块 `import` 后使用。

```
# suanshu.pg
public fn int add(int a, int b){ ... }
fn int helper(int x){ ... }        # 私有，仅本模块可见
```

```
# main.pg
import suanshu
fn void main(){
    os.print(suanshu.add(1, 2))
}
```

`import` 名称在当前文件内的作用域解析：`import` 声明的模块名 + 编译器内置模块 `os`。

内置模块 `os` 由运行时提供，无需 import（也可显式 import）：

```
os.print(x)        打印任意值并换行
os.write(s)        打印字符串，不换行
os.eprint(s)       打印到 stderr
os.readFile(path)  读整个文件为 string，失败返回 ""
os.writeFile(path, s) 写文件，成功 true
os.exists(path)    文件是否存在
os.run(cmd)        执行命令，返回退出码
os.argc()          参数个数
os.arg(i)          第 i 个参数
os.exit(code)      退出进程
```

---

## 4. 声明与语句

```
let x = 1              # 不可重新赋值(抛出编译期错误)
var y = 1.5            # 可重新赋值
var z: int = 0         # 显式类型
var a: int[:] = []     # 空数组

y = y + 1              # 赋值
y += 2
y++

if cond { ... } else if cond2 { ... } else { ... }
while cond { ... }
break
continue
return expr
```

**注意**：`if` / `while` 的条件不需要括号，花括号必须存在。

---

## 5. 函数

```
fn int add(int a, int b){ return a + b }
public fn void say(string s){ os.print(s) }
```

- 参数类型全部必须显式标注。
- 返回值类型必须显式标注（`void` 表示无返回值）。
- 返回类型为 `void` 的 `fn` 中 `return` 可省略表达式。
- 只允许 `return <expr>`，无多返回值。

---

## 6. 表达式

优先级从低到高：

```
1  ||
2  &&
3  == !=
4  < <= > >=
5  + -
6  * / %
7  一元 ! -  ++x --x
8  后缀 () . [] ++ --
```

数组字面量：`[1, 2, 3]`、`[]`（需在带类型上下文中）；
下标：`a[i]`；长度：`a.length`（属性，非方法）。

---

## 7. 编译器自身的项目结构

```
runtime/pg_runtime.h   纯 C 运行时（stage0 与 stage1 共用）
stage0/pg0.c           C 引导编译器：PureG -> C
self/pgc.pg            PureG 写的编译器：PureG -> C
build.ps1              三段自举链
```

stage0 与 stage1 输出的 C 语义必须完全一致，因此
`build.ps1` 的最后一步对 `stage1` 与 `stage2` 的产物做字节级比对。
