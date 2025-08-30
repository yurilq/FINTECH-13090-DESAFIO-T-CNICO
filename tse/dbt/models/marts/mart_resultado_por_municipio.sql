select
  nr_turno,
  ds_cargo,
  sg_uf,
  nm_municipio,
  nr_votavel,
  nm_votavel,
  sum(qt_votos) as qt_votos
from {{ ref('fct_eleicao') }}
group by 1,2,3,4,5,6
