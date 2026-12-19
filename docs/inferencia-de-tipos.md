# Inferência de tipos: Lia idiomática (L-id) x otimizada (L-opt)

Investigação lead-margaret-qk9.7. Medido com 2M pontos `Pf` (x/y Float64), Lia
idiomática sem `declare`.

## Causa raiz

A Lia não tem inferência própria: o código compilado é Julia, e o Julia infere
bem dentro de cada função. A perda está só nas **fronteiras de container**:
acumuladores e containers criados como `Vector{Any}` e valor inicial `Int` em
`sum`. Não há perda no `:type` real de struct, nem em `dotimes`/`aref`.

| Medida | Tempo |
|---|---|
| construir com `loop ... collect` (Vector{Any}, 2M alocações, 60% GC) | 105 ms |
| comprehension Julia equivalente | 8 ms |
| `(narrow v)` sobre o Vector{Any} (dá Vector{Pf}) | 33 ms |
| somar sobre Vector{Any} (`dolist`/`loop across`/`dotimes`+`aref`) | 47–106 ms |
| somar sobre Vector{Pf}, sem `declare` | 1,8–3 ms |

Os kwargs de `make-pf` (default `nothing`) não custam nada: o problema não é o
construtor.

## Pontos de perda

1. `src/loop.jl` (`_accumulator!`): `collect`/`append` iniciam em `Any[]`.
2. `make-array` (`src/core.jl`): sem `:initial-element` dá zeros Float64
   (`setf aref` de struct estoura em `convert`); com `:initial-element` ignora
   `:element-type` e usa `typeof(init)` (`nil` vira `Vector{Nothing}`).
3. `loop sum`/`count` começam em `0` (Int): o acumulador vira `Union{Int,Float64}`.
4. `defstruct` slot sem `:type` é `::Any` (floats boxed). **Não inferir** pelo
   default: `setf` e construtor admitem outros tipos.
5. `(push x place)` agora é forma especial e atribui ao place (qk9.12); cria um
   vetor novo a cada chamada (`append`), então não substitui `push!` em laço quente.

## Proposta priorizada

- **P1** `loop collect/append` sem `Any[]`. **Feito só o (b)** (acumulador
  `Union{}[]`, sem sizehint); o (a) comprehension não foi feito. Texto original: (a) laços simples (`for x in/across/
  from-below` + `collect`, sem `while/until/return`): emitir comprehension, o
  Julia infere o eltype (8 ms vs 105 ms). (b) caso geral: acumulador `Union{}[]`
  com helper `_loop_push!` que alarga o tipo (33 ms, preserva `Vector{Pf}` quando
  homogêneo); ao final, vazio vira `Any[]` para manter a semântica. Rever testes
  que esperam `Vector{Any}`.
- **P2** `loop sum/count`: inicializar com `zero(.)` do tipo do 1º termo (ou
  acumulador `Union{}` + helper). Ganho pequeno (~1 ms em 2M), elimina a
  instabilidade.
- **P3** `make-array`: respeitar `:element-type` com ou sem `:initial-element`
  (`Vector{T}(undef)`/`fill`). Sem ambos, manter Float64 e documentar.
- **P4** (opcional) `(narrow v)` já existe: documentar como idioma de
  L-id → L-opt e usar no harness como "L-id+narrow".
- **P5** não fazer: inferir `:type` de slot pelo default.

## Meta

Com P1, o build L-id cai de ~105 ms para ~10–35 ms (1–3x Julia) e a soma de
70–170 ms para ~2 ms (empate), desde que o consumidor receba `Vector{Pf}`.
