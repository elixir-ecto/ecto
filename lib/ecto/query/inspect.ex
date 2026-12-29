import Inspect.Algebra
import Kernel, except: [to_string: 1]

alias Ecto.Query.{BooleanExpr, DynamicExpr, JoinExpr, WithExpr, LimitExpr}

defimpl Inspect, for: Ecto.Query.DynamicExpr do
  def inspect(%DynamicExpr{fun: fun, binding: binding} = dynamic, opts)
      when is_function(fun, 1) and is_list(binding) do
    {first, last, named} =
      dynamic |> nested_bindings() |> Enum.map(&split_binding/1) |> :lists.unzip3()

    named = named |> Enum.concat() |> Enum.uniq_by(fn {as, _} -> as end)
    binding = merge_first(first) ++ merge_last(last) ++ named
    {binding, _} = Enum.map_reduce(binding, [], &unique_name/2)
    {query, names} = query_and_names(binding)

    {expr, _, params, subqueries, _, _} =
      Ecto.Query.Builder.Dynamic.fully_expand(query, dynamic)

    query_expr = %{expr: expr, params: params, subqueries: subqueries}
    inspected = Inspect.Ecto.Query.expr(expr, List.to_tuple(names), query_expr)

    container_doc("dynamic(", [Macro.to_string(binding), inspected], ")", opts, fn str, _ ->
      str
    end)
  end

  # The binding lists of the dynamic and of all dynamics interpolated in it
  defp nested_bindings(%{fun: fun, binding: binding}) do
    binding =
      Enum.map(binding, fn
        {{:^, _, [as]}, bind} when is_atom(as) -> {as, bind}
        other -> other
      end)

    {query, _} = query_and_names(binding)
    {_, params, _, _} = fun.(query)
    nested = for {%DynamicExpr{} = dynamic, _} <- params, do: nested_bindings(dynamic)
    [binding | Enum.concat(nested)]
  end

  # Bindings from `...` on are counted from the end, so named ones go before them
  defp query_and_names(binding) do
    {first, last, named} = split_binding(binding)
    vars = first ++ Enum.map(named, &elem(&1, 1)) ++ last
    joins = List.duplicate(%JoinExpr{}, max(length(vars) - 1, 0))
    aliases = for {{as, _}, ix} <- Enum.with_index(named, length(first)), into: %{}, do: {as, ix}
    {%Ecto.Query{joins: joins, aliases: aliases}, Enum.map(vars, &elem(&1, 0))}
  end

  defp split_binding(binding) do
    {named, positional} = Enum.split_with(binding, &match?({_, {_, _, _}}, &1))
    {first, last} = Enum.split_while(positional, &(not match?({:..., _, _}, &1)))
    {first, last, named}
  end

  # Merges positional bindings slot by slot, keeping the first name that is not `_`
  defp merge_first(lists), do: Enum.reduce(lists, [], &merge_vars(&2, &1))

  # Bindings after `...` are merged slot by slot from the end
  defp merge_last(lists) do
    case for [{:..., _, _} = dots | vars] <- lists, do: {dots, Enum.reverse(vars)} do
      [] ->
        []

      [{dots, _} | _] = lists ->
        vars = lists |> Enum.map(&elem(&1, 1)) |> merge_first()
        [dots | Enum.reverse(vars)]
    end
  end

  defp merge_vars([{:_, _, _} | left], [var | right]), do: [var | merge_vars(left, right)]
  defp merge_vars([var | left], [_ | right]), do: [var | merge_vars(left, right)]
  defp merge_vars(left, []), do: left
  defp merge_vars([], right), do: right

  # Different bindings may have the same name in different dynamics
  defp unique_name({as, {_, _, _} = var}, taken) do
    {var, taken} = unique_name(var, taken)
    {{as, var}, taken}
  end

  defp unique_name({name, meta, context}, taken) do
    if name != :_ and name in taken,
      do: unique_name({:"#{name}1", meta, context}, taken),
      else: {{name, meta, context}, [name | taken]}
  end
end

defimpl Inspect, for: Ecto.Query do
  @doc false
  def inspect(query, opts) do
    list =
      Enum.map(to_list(query), fn
        {key, string} ->
          concat(Atom.to_string(key) <> ": ", string)

        string ->
          string
      end)

    result = container_doc("#Ecto.Query<", list, ">", opts, fn str, _ -> str end)

    case query.with_ctes do
      %WithExpr{recursive: recursive, queries: [_ | _] = queries} ->
        with_ctes =
          Enum.map(queries, fn {name, cte_opts, query} ->
            cte =
              case query do
                %Ecto.Query{} -> __MODULE__.inspect(query, opts)
                %Ecto.Query.QueryExpr{} -> expr(query, {})
              end

            concat([
              "|> with_cte(\"" <> name <> "\", materialized: ",
              inspect(Map.get(cte_opts, :materialized)),
              ", as: ",
              cte,
              ")"
            ])
          end)

        result = if recursive, do: glue(result, "\n", "|> recursive_ctes(true)"), else: result
        [result | with_ctes] |> Enum.intersperse(break("\n")) |> concat()

      _ ->
        result
    end
  end

  @doc false
  def to_string(query) do
    Enum.map_join(to_list(query), ",\n  ", fn
      {key, string} ->
        Atom.to_string(key) <> ": " <> string

      string ->
        string
    end)
  end

  @doc false
  def inspect_fragment({:fragment, _, parts}) do
    Macro.to_string({:fragment, [], unmerge_fragments(parts, "", [])})
  end

  defp to_list(
         %{
           joins: joins,
           wheres: wheres,
           group_bys: group_bys,
           havings: havings,
           order_bys: order_bys,
           updates: updates,
           windows: windows,
           combinations: combinations,
           assocs: assocs
         } = query
       )
       when is_list(joins) and is_list(wheres) and is_list(group_bys) and is_list(havings) and
              is_list(order_bys) and is_list(updates) and is_list(windows) and
              is_list(combinations) and is_list(assocs) do
    names =
      query
      |> collect_sources()
      |> generate_letters()
      |> generate_names()
      |> List.to_tuple()

    from = bound_from(query.from, elem(names, 0), names)
    joins = joins(query.joins, names)
    preloads = preloads(query.preloads)
    assocs = assocs(query.assocs, names)
    windows = windows(query.windows, names)
    combinations = combinations(query.combinations)
    limit = limit(query.limit, names)

    wheres = bool_exprs(%{and: :where, or: :or_where}, query.wheres, names)
    group_bys = kw_exprs(:group_by, query.group_bys, names)
    havings = bool_exprs(%{and: :having, or: :or_having}, query.havings, names)
    order_bys = kw_exprs(:order_by, query.order_bys, names)
    updates = kw_exprs(:update, query.updates, names)

    lock = lock(query.lock, names)
    offset = kw_expr(:offset, query.offset, names)
    select = kw_expr(:select, query.select, names)
    distinct = kw_expr(:distinct, query.distinct, names)

    Enum.concat([
      from,
      joins,
      wheres,
      group_bys,
      havings,
      windows,
      combinations,
      order_bys,
      limit,
      offset,
      lock,
      distinct,
      updates,
      select,
      preloads,
      assocs
    ])
  end

  defp bound_from(nil, name, _names), do: ["from #{name} in query"]

  defp bound_from(from, name, names) do
    ["from #{name} in #{inspect_source(from, names)}"] ++ kw_as_and_prefix(from)
  end

  defp inspect_source(%{source: %Ecto.Query{} = query}, _names), do: "^" <> inspect(query)

  defp inspect_source(%{source: %Ecto.SubQuery{query: query}}, _names),
    do: "subquery(#{to_string(query)})"

  defp inspect_source(%{source: {source, nil}}, _names), do: inspect(source)
  defp inspect_source(%{source: {nil, schema}}, _names), do: inspect(schema)

  defp inspect_source(%{source: {:fragment, _, _} = source} = part, names),
    do: "#{expr(source, names, part)}"

  defp inspect_source(%{source: {:values, _, [types | _]}}, _names) do
    fields = Keyword.keys(types)
    "values (#{Enum.join(fields, ", ")})"
  end

  defp inspect_source(%{source: {source, schema}} = part, names) do
    source = if is_binary(source), do: source, else: "#{expr(source, names, part)}"
    inspect(if source == schema.__schema__(:source), do: schema, else: {source, schema})
  end

  defp joins(joins, names) do
    joins
    |> Enum.with_index()
    |> Enum.flat_map(fn {%JoinExpr{ix: expr_ix} = expr, ix} ->
      join(expr, elem(names, expr_ix || ix + 1), names)
    end)
  end

  defp join(%JoinExpr{qual: qual, assoc: {ix, right}, on: on} = join, name, names) do
    string = "#{name} in assoc(#{elem(names, ix)}, #{inspect(right)})"
    [{join_qual(qual), string}] ++ kw_as_and_prefix(join) ++ maybe_on(on, names)
  end

  defp join(%JoinExpr{qual: qual, on: on} = join, name, names) do
    string = "#{name} in #{inspect_source(join, names)}"
    [{join_qual(qual), string}] ++ kw_as_and_prefix(join) ++ [on: expr(on, names)]
  end

  defp maybe_on(%BooleanExpr{expr: true}, _names), do: []
  defp maybe_on(%BooleanExpr{} = on, names), do: [on: expr(on, names)]

  defp preloads([]), do: []
  defp preloads(preloads), do: [preload: inspect(preloads)]

  defp assocs([], _names), do: []
  defp assocs(assocs, names), do: [preload: expr(assocs(assocs), names, %{})]

  defp assocs(assocs) when is_list(assocs) do
    Enum.map(assocs, fn
      {field, {idx, []}} ->
        {field, {:&, [], [idx]}}

      {field, {idx, children}} ->
        {field, {{:&, [], [idx]}, assocs(children)}}
    end)
  end

  defp windows(windows, names) do
    Enum.map(windows, &window(&1, names))
  end

  defp window({name, %{expr: definition} = part}, names) do
    {:windows, "[" <> Atom.to_string(name) <> ": " <> expr(definition, names, part) <> "]"}
  end

  defp combinations(combinations) do
    Enum.map(combinations, fn {key, val} -> {key, "(" <> to_string(val) <> ")"} end)
  end

  defp limit(nil, _names), do: []

  defp limit(%LimitExpr{with_ties: false} = limit, names) do
    [{:limit, expr(limit, names)}]
  end

  defp limit(%LimitExpr{with_ties: with_ties} = limit, names) do
    [{:limit, expr(limit, names)}] ++ kw_inspect(:with_ties, with_ties)
  end

  defp lock(nil, _names), do: []
  defp lock(lock, names), do: [lock: expr(lock, names, %{})]

  defp bool_exprs(keys, exprs, names) do
    Enum.map(exprs, fn %{expr: expr, op: op} = part ->
      {Map.fetch!(keys, op), expr(expr, names, part)}
    end)
  end

  defp kw_exprs(key, exprs, names) do
    Enum.map(exprs, &{key, expr(&1, names)})
  end

  defp kw_expr(_key, nil, _names), do: []
  defp kw_expr(key, expr, names), do: [{key, expr(expr, names)}]

  defp kw_inspect(_key, nil), do: []
  defp kw_inspect(key, val), do: [{key, inspect(val)}]

  defp kw_as_and_prefix(%{as: as, prefix: prefix}) do
    kw_inspect(:as, as) ++ kw_inspect(:prefix, prefix)
  end

  defp expr(%{expr: expr} = part, names) do
    expr(expr, names, part)
  end

  @doc false
  def expr(expr, names, part) do
    expr
    |> Macro.traverse(:ok, &{prewalk(&1, names), &2}, &{postwalk(&1, names, part), &2})
    |> elem(0)
    |> macro_to_string()
  end

  defp macro_to_string(expr), do: Macro.to_string(expr)

  # Tagged values
  defp prewalk(%Ecto.Query.Tagged{value: value, tag: nil}, _) do
    value
  end

  defp prewalk(%Ecto.Query.Tagged{value: value, tag: tag}, _) do
    {:type, [], [value, tag]}
  end

  defp prewalk({{:., dot_meta, [{:&, _, [ix]}, field]}, meta, []}, names) do
    {{:., dot_meta, [binding(names, ix), field]}, meta, []}
  end

  defp prewalk(node, _) do
    node
  end

  # Convert variables to proper names
  defp postwalk({:&, _, [ix]}, names, part) do
    binding_to_expr(ix, names, part)
  end

  # Format field/2 with string name
  defp postwalk({{:., _, [{_, _, _} = binding, field]}, meta, []}, _names, _part)
       when is_binary(field) do
    {:field, meta, [binding, field]}
  end

  # Remove parens from field calls
  defp postwalk({{:., _, [_, _]} = dot, meta, []}, _names, _part) do
    {dot, [no_parens: true] ++ meta, []}
  end

  # Interpolated unknown value
  defp postwalk({:^, _, [_ix, _len]}, _names, _part) do
    {:^, [], [{:..., [], nil}]}
  end

  # Interpolated known value
  defp postwalk({:^, _, [ix]}, _, %{params: params}) do
    case is_list(params) and Enum.at(params, ix) do
      {values, {:splice, _type}} -> {:splice, Enum.map(values, &interpolated/1)}
      {value, _type} -> interpolated(value)
      _ -> {:^, [], [{:..., [], nil}]}
    end
  end

  # Types need to be converted back to AST for fields
  defp postwalk({:type, meta, [expr, type]}, names, part) do
    {:type, meta, [expr, type_to_expr(type, names, part)]}
  end

  # For keyword and interpolated fragments use normal escaping
  defp postwalk({:fragment, _, [{_, _} | _] = parts}, _names, _part) do
    {:fragment, [], unmerge_fragments(parts, "", [])}
  end

  # Subqueries
  defp postwalk({:subquery, i}, _names, %{subqueries: subqueries}) when is_list(subqueries) do
    {:subquery, [], [Enum.fetch!(subqueries, i).query]}
  end

  # Jason
  defp postwalk({:json_extract_path, meta, [expr, {:^, _, [path]}]}, names, part)
       when is_list(path) do
    path = Enum.map(path, &{:^, [], [&1]})
    postwalk({:json_extract_path, meta, [expr, path]}, names, part)
  end

  defp postwalk({:json_extract_path, _, [expr, path]}, _names, _part) when is_list(path) do
    Enum.reduce(path, expr, fn element, acc ->
      {{:., [], [Access, :get]}, [], [acc, element]}
    end)
  end

  defp postwalk(node, _names, _part) do
    node
  end

  # Wrap the head in a block so it is not treated as a charlist
  defp interpolated([head | tail]), do: {:^, [], [[{:__block__, [], [head]} | tail]]}
  defp interpolated(value), do: {:^, [], [value]}

  defp binding_to_expr(ix, names, part) do
    case part do
      %{take: %{^ix => {:any, fields}}} when ix == 0 ->
        fields

      %{take: %{^ix => {tag, fields}}} ->
        {tag, [], [binding(names, ix), fields]}

      _ ->
        binding(names, ix)
    end
  end

  defp type_to_expr({ix, type}, names, part) when is_integer(ix) do
    {{:., [], [binding_to_expr(ix, names, part), type]}, [no_parens: true], []}
  end

  defp type_to_expr({composite, type}, names, part) when is_atom(composite) do
    {composite, type_to_expr(type, names, part)}
  end

  defp type_to_expr(type, _names, _part) do
    type
  end

  # A spliced list has one comma-separated placeholder per element, all of them
  # pointing to the whole list, so print it once and skip the other placeholders
  defp unmerge_fragments([{:raw, s}, {:expr, {:splice, values}} | t], frag, args) do
    marks = Enum.map_join(values, ",", fn _ -> "?" end)
    t = Enum.drop(t, 2 * (length(values) - 1))
    unmerge_fragments(t, frag <> escape_fragment(s) <> marks, Enum.reverse(values, args))
  end

  # An empty splice has no placeholder
  defp unmerge_fragments([{:raw, s1}, {:raw, s2} | t], frag, args) do
    unmerge_fragments([{:raw, s1 <> s2} | t], frag, args)
  end

  defp unmerge_fragments([{:raw, s}, {:expr, v} | t], frag, args) do
    unmerge_fragments(t, frag <> escape_fragment(s) <> "?", [v | args])
  end

  defp unmerge_fragments([{:raw, s}], frag, args) do
    [frag <> escape_fragment(s) | Enum.reverse(args)]
  end

  # Unescaped question marks are parsed as arguments
  defp escape_fragment(s), do: String.replace(s, "?", "\\?")

  defp join_qual(:inner), do: :join
  defp join_qual(:inner_lateral), do: :inner_lateral_join
  defp join_qual(:left), do: :left_join
  defp join_qual(:left_lateral), do: :left_lateral_join
  defp join_qual(:right), do: :right_join
  defp join_qual(:full), do: :full_join
  defp join_qual(:cross), do: :cross_join
  defp join_qual(:cross_lateral), do: :cross_lateral_join

  defp collect_sources(%{from: nil, joins: joins}) do
    ["query" | join_sources(joins)]
  end

  defp collect_sources(%{from: %{source: source}, joins: joins}) do
    [from_sources(source) | join_sources(joins)]
  end

  defp from_sources(%Ecto.SubQuery{query: %{from: %{source: source}}}), do: from_sources(source)
  defp from_sources({source, schema}), do: schema || source
  defp from_sources(nil), do: "query"
  defp from_sources({:fragment, _, _}), do: "fragment"
  defp from_sources({:values, _, _}), do: "values"

  defp join_sources(joins) do
    joins
    |> Enum.sort_by(fn %JoinExpr{ix: ix} -> ix end)
    |> Enum.map(fn
      %JoinExpr{assoc: {_var, assoc}} ->
        assoc

      %JoinExpr{source: {:fragment, _, _}} ->
        "fragment"

      %JoinExpr{source: %Ecto.Query{from: %{source: source}}} ->
        from_sources(source)

      %JoinExpr{source: source} ->
        from_sources(source)
    end)
  end

  defp generate_letters(sources) do
    Enum.map(sources, fn source ->
      source
      |> source_to_string()
      |> normalize_source()
      |> String.first()
      |> String.downcase()
    end)
  end

  defp generate_names(letters) do
    {names, _} = Enum.map_reduce(letters, 0, &{:"#{&1}#{&2}", &2 + 1})
    names
  end

  defp source_to_string(source) when is_atom(source), do: Atom.to_string(source)
  defp source_to_string(source) when is_binary(source), do: source

  defp binding(names, pos) when is_integer(pos) do
    try do
      {elem(names, pos), [], nil}
    rescue
      ArgumentError -> {:"unknown_binding_#{pos}!", [], nil}
    end
  end

  defp normalize_source("Elixir." <> _ = source),
    do: source |> Module.split() |> List.last()

  defp normalize_source(source),
    do: source
end
