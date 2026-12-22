# Compilação AOT: `lia compile`

    lia compile src/main.lisp -o build/main.jl

Gera um módulo `.jl` por arquivo `.lisp`. Os namespaces (`ns`, `require`) também
compilam: veja [`ns` e `require`](#ns-e-require).
Sem `-o`, a saída fica ao lado da fonte (`main.jl`).

Para cada `.jl` gravado, imprime `compilado CAMINHO`; se nada precisou mudar,
`em dia CAMINHO`. O código de saída é 0 em sucesso, 1 em erro de compilação e
2 em argumentos inválidos (`-o` sem arquivo, argumento extra ou desconhecido).

## Usar o resultado

```julia
module App
    include("build/main.jl")   # faz o mesmo que `lia src/main.lisp`
end
```

O `.jl` produz o mesmo resultado que `lia src/main.lisp`, mas sem reler nem
recompilar o `.lisp`.

- Cada forma de topo é compilada em ordem e também avaliada num ambiente de
  trabalho, pois as formas seguintes dependem de `defmacro`/`defun`.
- A saída só tem Expr já emitidos: nada de reader nem compilador em tempo de
  execução. Basta `include("build/main.jl")` num módulo; ele faz `import Lia` e
  `Lia.import_core!`.
- `(load "arq")` de topo vira `include` do `.jl` de `arq`, compilado antes. Os
  `.jl` das dependências espelham o caminho relativo ao arquivo de entrada,
  sob o diretório de `-o`. Dependências fora do diretório da entrada dão erro.
- Um `(load ...)` que não está no topo (dentro de `defun`, `let`...) continua
  resolvido em tempo de execução, lendo o `.lisp`.
- Invalidação: o cabeçalho de cada `.jl` guarda o hash dos `.lisp` de que
  depende. Se nada mudou, `lia compile` não faz nada (`em dia`). Se algo mudou,
  o grafo é recompilado (as macros precisam do ambiente de trabalho), mas só
  se regrava o `.jl` cujo texto mudou.
- Erros saem como `arquivo:linha: mensagem`; ciclos de `load` são detectados.

## `ns` e `require`

    (ns main (:require [my.util :as u :refer [double]]))
    (println (u/double 4) (double 5))

Um arquivo com `ns` compila como roda: as formas que vêm depois de `(ns x ...)` (ou de
`(in-ns 'x)`) vão para o módulo do namespace `x`, e `u/f`, `:as`, `:refer` e `:use` valem.
O `.jl` guarda o que o `ns` faz e o registro de namespaces o encontra pelo nome.

- As bibliotecas de `(:require ...)`, `(:use ...)` e de um `(require ...)` de topo
  também são compiladas, cada uma no seu `.jl`, que espelha o caminho do `.lia`
  sob o diretório de `-o` (`my/util.lia` vira `my/util.jl`), e incluídas antes
  da forma que as pede. Como em `require`, uma biblioteca roda uma vez só e começa
  num ambiente próprio, e dois namespaces podem se requerer mutuamente
  (`(require ...)` sem `ns` em volta não: dá erro de ciclo).
- O `.jl` carrega de outro diretório e sem os `.lia`: nenhum arquivo é procurado
  em tempo de execução.
- A invalidação é a de `load`: o cabeçalho do `.jl` guarda também o hash das
  bibliotecas, e mudar uma delas recompila o grafo.
- Uma macro de biblioteca só existe em tempo de compilação: a que o `:refer` traz
  já foi expandida, e o nome dela sai do `:refer` do `.jl`.
- `lia compile` trabalha com um registro de namespaces vazio e devolve o do
  processo ao terminar: o que o programa define na compilação não vaza, e um
  namespace já carregado no processo não esconde o arquivo da biblioteca.
- Uma biblioteca achada fora do diretório da entrada (`LIA_PATH`, ou o `lib/` da
  instalação, como `symbolic`) também compila: o `.jl` dela vai para `_lib/` sob o
  diretório de `-o`, pelo nome do namespace (`symbolic` vira `_lib/symbolic.jl`).
  O que a biblioteca faz ao carregar (`symbolic` instala o Symbolics se faltar)
  acontece quando o `.jl` carrega, como no interpretador.

## Limitações

- Um `(load ...)` fora do diretório do arquivo de entrada dá erro de compilação: o
  `.jl` dele não teria onde ficar. (Uma biblioteca de `require` não tem esse limite,
  veja acima.)
- `(require ... :reload)` dá erro de compilação. Um `(require ...)` que não está
  no topo (dentro de `defun`, `let`...) continua resolvido em tempo de execução,
  procurando o `.lia`.
- Um `(load ...)` fora do topo roda em execução com um ambiente novo: não vê as
  macros definidas nos arquivos compilados (elas só existem em tempo de
  compilação) e resolve o caminho pelo diretório de trabalho.
- Uma macro que embute no código um valor sem forma literal (função anônima,
  por exemplo) não sobrevive: o `.jl` guarda texto, e esse valor não se
  reconstrói. Use `lia arquivo.lisp` nesses casos.

## Em pacotes Julia: `@include_lisp`

Um pacote Julia com dependência de Lia pode ter código em `.lisp`:

```julia
module LiaDemo
using Lia
@include_lisp "lisp/main.lisp"   # relativo a este arquivo
end
```

`Lia.include_lisp(mod, caminho)` é a forma em função (caminho relativo ao
diretório de trabalho). No nível de topo do módulo, o `.lisp` e os que ele
carrega por `(load ...)` são lidos, compilados e avaliados em `mod` durante a
precompilação; o resultado fica no cache e o pacote carregado não paga reader
nem compilador. Os `.lisp` entram como dependências da precompilação
(`include_dependency`): editar um deles refaz o cache. As macros definidas nos
`.lisp` valem entre eles, mas não para o código Julia do pacote. Exemplo:
`examples/lia-demo`. Aqui o `ns` não muda o destino das definições, que continuam
no módulo do pacote, e `:require`, `:use`, `:require-jl` e `(require ...)` dão
erro de compilação: o módulo carregado não tem registro de namespaces.

## Extensões `.lia` e `.lisp`

`lia compile` aceita `.lia` e `.lisp`. Um nome sem extensão em `(load "x")`
resolve para `x.lia` antes de `x.lisp`. Se `x.lia` e `x.lisp` forem carregados
explicitamente no mesmo programa, os dois gerariam `x.jl`: evite ter os dois.
