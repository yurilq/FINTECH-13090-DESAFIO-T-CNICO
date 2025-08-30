select
  s.nr_turno,
  s.sg_uf,
  s.nm_municipio,
  s.ds_cargo_pergunta as ds_cargo,
  s.nr_votavel,
  s.nm_votavel,
  s.qt_votos
from {{ ref('stg_bu_votes') }} s
