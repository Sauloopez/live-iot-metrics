# Script for populating the database. You can run it as:
#
#     mix run priv/repo/seeds.exs
#
# Seeds common biopreparation recipes whose ranges come from the literature, with the
# parameters of the quality index (ICB, LiveMetrics.Quality.ICB) of each property. Running it
# again skips the recipes that already exist (by name).
#
# How the ranges were set:
#
#   * pH and electrical conductivity (EC, dS/m = mS/cm) come from the cited studies.
#   * ORP ranges are the mean ± 2 standard deviations reported for the process (about 95 %
#     of what a well working digester shows), so the bell curve stays high inside them.
#   * EC uses a "decreasing" curve (less salt is better, phytotoxicity above the threshold):
#     the threshold (max) is where the subindex is 0.5.
#   * Temperature is the mesophilic range (20–40 °C): the final index is the one at the end
#     of the batch, when the product should be stable.
#   * k1/k2 are left empty so each type uses LiveMetrics.Quality.Defaults.
#   * The weights are a criterion of this work, not of the literature: pH and ORP describe
#     the fermentation directly, EC the salt load of the product, temperature its stability.
#     A weight of 0 keeps a property for monitoring only.
#
# Sources (Zotero library of the project):
#
#   [1] Cano-Hernández, M. et al. (2016). Caracterización de bioles de la fermentación
#       anaeróbica de excretas bovinas y porcinas. Agrociencia, 50(4), 471–479.
#   [2] Manzano Vela, D. R., Ortega Castro, J. O. y Arias Moya, A. E. (2024). Caracterización
#       fisicoquímica del Biol en varias mezclas generadas por biodigestión. Revista Recursos
#       Naturales Producción y Sostenibilidad, 3(1), 22–31. doi:10.61236/renpys.v3i1.596
#   [3] Medina Saavedra, T. et al. (2024). Monitoring of a bocashi-type fertilizer during the
#       production process. Journal of Agricultural Sciences Research, 4(3).
#       doi:10.22533/at.ed.973432426028
#   [4] Restrepo Rivera, J. y Hensel, J. (2009). Manual práctico de agricultura orgánica y
#       panes de piedra. Cali.

alias LiveMetrics.Models.Recipes
alias LiveMetrics.Repo

range = fn type, min, max, curve, weight ->
  %{
    "sensor_type" => type,
    "min_value" => min,
    "max_value" => max,
    "curve" => curve,
    "weight" => weight
  }
end

recipes = [
  %{
    "name" => "Biol bovino (biodigestor)",
    "description" => """
    Abono líquido de la fermentación anaeróbica de estiércol bovino en un biodigestor tubular, \
    en condiciones mesófilas, durante unos dos meses [1].

    Preparación: estiércol bovino fresco y agua en proporción 1:3; el biodigestor se mantiene \
    cerrado y se agita a diario. El biol se toma a la salida del biodigestor [1].

    Calidad (ICB):
    - pH 6.0–7.8: intervalo idóneo de la fermentación anaeróbica (Safley, 1992, citado en [1]).
    - CE < 11.7 dS/m: el biol bovino mostró 8.94 ± 2.8 dS/m [1]; el umbral es la media más una \
    desviación. Diluir antes de aplicar en suelos o cultivos sensibles a la salinidad.
    - ORP −406 a −210 mV: −308 ± 49 mV en el biol bovino, propio de un proceso fuertemente \
    reductor [1].
    - Temperatura 20–40 °C: intervalo mesófilo; el estudio registró 22.4 °C [1].

    Fuentes: [1] Cano-Hernández et al. (2016), Agrociencia 50(4): 471–479.
    """,
    "property_ranges" => [
      range.("ph", 6.0, 7.8, "bell", 0.30),
      range.("ec", 0.0, 11.7, "decreasing", 0.25),
      range.("orp", -406.0, -210.0, "bell", 0.25),
      range.("temperature", 20.0, 40.0, "bell", 0.20)
    ]
  },
  %{
    "name" => "Biol porcino (biodigestor)",
    "description" => """
    Abono líquido de la fermentación anaeróbica de estiércol porcino en un biodigestor tubular, \
    en condiciones mesófilas, durante unos dos meses [1].

    Preparación: estiércol porcino fresco y agua en proporción 1:2; el biodigestor se mantiene \
    cerrado y se agita a diario. El biol se toma a la salida del biodigestor [1].

    Calidad (ICB):
    - pH 6.0–7.8: intervalo idóneo de la fermentación anaeróbica (Safley, 1992, citado en [1]).
    - CE < 11.1 dS/m: el biol porcino mostró 8.4 ± 2.71 dS/m [1]; el umbral es la media más una \
    desviación.
    - ORP −314 a −132 mV: −223 ± 45 mV en el biol porcino [1].
    - Temperatura 20–40 °C: intervalo mesófilo; el estudio registró 23.1 °C [1].

    Fuentes: [1] Cano-Hernández et al. (2016), Agrociencia 50(4): 471–479.
    """,
    "property_ranges" => [
      range.("ph", 6.0, 7.8, "bell", 0.30),
      range.("ec", 0.0, 11.1, "decreasing", 0.25),
      range.("orp", -314.0, -132.0, "bell", 0.25),
      range.("temperature", 20.0, 40.0, "bell", 0.20)
    ]
  },
  %{
    "name" => "Biol enriquecido (melaza, leche, ceniza y alfalfa)",
    "description" => """
    Biol bovino enriquecido, la "formulación optimizada" de [2]: la que dio más N, P, K, Ca y Mg \
    entre las tres evaluadas, en 14 días de fermentación anaeróbica.

    Preparación (para unos 178 L): 50 kg de estiércol bovino, 12 L de melaza, 5 L de leche, \
    3 kg de ceniza, 4 kg de hoja de alfalfa y 100 L de agua, en biodigestor tubular [2].

    Calidad (ICB):
    - pH 6.0–7.8: intervalo idóneo de la fermentación anaeróbica [1]; las formulaciones de [2] \
    dieron 7.17 y 7.61 (la tradicional, 8.32, resultó alcalina).
    - CE < 7.3 dS/m: las formulaciones enriquecidas dieron 3.14 y 7.06 mS/cm; la tradicional, \
    7.28 mS/cm, se clasificó como salina [2].
    - ORP −406 a −210 mV: [2] no lo midió; se toma el del biol bovino [1], mismo sustrato y \
    proceso.
    - Temperatura 20–40 °C: intervalo mesófilo [1].

    Fuentes: [1] Cano-Hernández et al. (2016), Agrociencia 50(4): 471–479. [2] Manzano Vela et \
    al. (2024), Rev. Recursos Naturales Producción y Sostenibilidad 3(1): 22–31.
    """,
    "property_ranges" => [
      range.("ph", 6.0, 7.8, "bell", 0.30),
      range.("ec", 0.0, 7.3, "decreasing", 0.25),
      range.("orp", -406.0, -210.0, "bell", 0.25),
      range.("temperature", 20.0, 40.0, "bell", 0.20)
    ]
  },
  %{
    "name" => "Bocashi",
    "description" => """
    Abono orgánico sólido fermentado, según la metodología de Restrepo con modificaciones [3][4]. \
    El proceso pasa por una fase termófila (45–70 °C, días 1 a 6) que elimina patógenos y \
    termina en fase mesófila; a los 15 días el producto está maduro [3].

    Preparación: 4 bultos de estiércol, 3 de rastrojo molido, 1 de salvado, 1 de ceniza, 2 kg de \
    cal y 2 L de melaza. Se humedece hasta 50–60 % (prueba del puño) y se voltea a diario \
    durante 15 días para controlar la temperatura y airear [3]. Restrepo recomienda que la mezcla \
    no supere 50 °C (citado en [3]).

    Calidad (ICB) del producto maduro:
    - pH 6.1–7.9: el bocashi maduro dio 7.0 ± 0.9 [3].
    - CE < 4 dS/m: por encima de 4 dS/m el abono puede ser fitotóxico (Francou et al., 2005, \
    citado en [3]); el bocashi maduro dio 0.29 ± 0.2 dS/m.
    - Temperatura 20–40 °C: fase mesófila (Sundberg et al., 2004, citado en [3]); el producto \
    terminó en 34 °C. Una pila aún caliente (fase termófila) no está madura y baja el índice.
    - Humedad 50–60 %: solo seguimiento (peso 0), es la humedad de preparación [3].

    Fuentes: [3] Medina Saavedra et al. (2024), J. Agric. Sci. Res. 4(3). [4] Restrepo Rivera \
    y Hensel (2009), Manual práctico de agricultura orgánica y panes de piedra.
    """,
    "property_ranges" => [
      range.("ph", 6.1, 7.9, "bell", 0.40),
      range.("ec", 0.0, 4.0, "decreasing", 0.35),
      range.("temperature", 20.0, 40.0, "bell", 0.25),
      range.("moisture", 50.0, 60.0, "bell", 0.0)
    ]
  }
]

for attrs <- recipes do
  name = attrs["name"]

  if Repo.get_by(Recipes, name: name) do
    IO.puts("Recipe already exists, skipped: #{name}")
  else
    {:ok, _recipe} = Recipes.create(Map.put(attrs, "quality_enabled", true))
    IO.puts("Recipe created: #{name}")
  end
end
