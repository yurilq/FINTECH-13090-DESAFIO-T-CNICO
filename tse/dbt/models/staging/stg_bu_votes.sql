with src as (
    select
        cast(nr_turno as integer) as nr_turno,
        sg_uf,
        nm_municipio,
        ds_cargo_pergunta,
        cast(nr_votavel as varchar) as nr_votavel,
        nm_votavel,
        cast(qt_votos as integer) as qt_votos
    from staging.bu_2022
)
select * from src
