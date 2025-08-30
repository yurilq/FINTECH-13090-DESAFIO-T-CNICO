select
  nr_turno,
  nr_votavel,
  nm_votavel,
  sum(qt_votos) as qt_votos
from {{ ref('fct_eleicao') }}
where ds_cargo ilike 'PRESIDENTE%'
group by 1,2,3
