select
  nr_turno,
  ds_cargo,
  sg_uf,
  nr_votavel,
  nm_votavel,
  sum(qt_votos) as qt_votos
from {{ ref('fct_eleicao') }}
where ds_cargo ilike 'PRESIDENTE%' or ds_cargo ilike 'GOVERNADOR%'
group by 1,2,3,4,5
