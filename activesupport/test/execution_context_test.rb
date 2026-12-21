# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/execution_context/test_helper"
require "active_support/testing/ractors_assertions"

class ExecutionContextTest < ActiveSupport::TestCase
  # ExecutionContext is automatically reset in Rails app via executor hooks set in railtie
  # But not in Active Support's own test suite.
  include ActiveSupport::ExecutionContext::TestHelper
  include ActiveSupport::Testing::RactorsAssertions

  test "#set restore the modified keys when the block exits" do
    assert_nil ActiveSupport::ExecutionContext.to_h[:foo]
    ActiveSupport::ExecutionContext.set(foo: "bar") do
      assert_equal "bar", ActiveSupport::ExecutionContext.to_h[:foo]
      ActiveSupport::ExecutionContext.set(foo: "plop") do
        assert_equal "plop", ActiveSupport::ExecutionContext.to_h[:foo]
      end
      assert_equal "bar", ActiveSupport::ExecutionContext.to_h[:foo]

      ActiveSupport::ExecutionContext[:direct_assignment] = "present"
      ActiveSupport::ExecutionContext.set(multi_assignment: "present")
    end

    assert_nil ActiveSupport::ExecutionContext.to_h[:foo]

    assert_equal "present", ActiveSupport::ExecutionContext.to_h[:direct_assignment]
    assert_equal "present", ActiveSupport::ExecutionContext.to_h[:multi_assignment]
  end

  test "#pop after #flush does not corrupt execution context" do
    ActiveSupport::ExecutionContext.with(nestable: true) do
      # simulate executor hooks from active_support/railtie.rb
      executor = Class.new(ActiveSupport::Executor)

      executor.to_run do
        ActiveSupport::ExecutionContext.push
      end
      executor.to_complete do
        ActiveSupport::ExecutionContext.pop
      end
      executor.wrap do
        # simulate app.reloader.before_class_unload hooks from active_support/railtie.rb
        ActiveSupport::ExecutionContext.flush
      end

      assert_equal({}, ActiveSupport::ExecutionContext.to_h)
    end
  end

  test "#set coerce keys to symbol" do
    ActiveSupport::ExecutionContext.set("foo" => "bar") do
      assert_equal "bar", ActiveSupport::ExecutionContext.to_h[:foo]
    end
  end

  test "#[]= coerce keys to symbol" do
    ActiveSupport::ExecutionContext["symbol_key"] = "symbolized"
    assert_equal "symbolized", ActiveSupport::ExecutionContext.to_h[:symbol_key]
  end

  test "#to_h returns a copy of the context" do
    ActiveSupport::ExecutionContext[:foo] = 42
    context = ActiveSupport::ExecutionContext.to_h
    context[:foo] = 43
    assert_equal 42, ActiveSupport::ExecutionContext.to_h[:foo]
  end

  test "callbacks are ractor safe" do
    ActiveSupport::ExecutionContext.with(after_change_callbacks: [].freeze) do
      ActiveSupport::ExecutionContext.after_change(&ActiveSupport::Ractors.shareable_proc { })

      assert_ractor_shareable ActiveSupport::ExecutionContext.after_change_callbacks
    end
  end

  test "after_change callbacks run on #push, #pop, #clear, and #flush" do
    calls = 0

    ActiveSupport::ExecutionContext.with(after_change_callbacks: [].freeze, nestable: false) do
      ActiveSupport::ExecutionContext.after_change { calls += 1 }

      ActiveSupport::ExecutionContext.clear
      assert_equal 1, calls

      ActiveSupport::ExecutionContext.push
      assert_equal 2, calls

      ActiveSupport::ExecutionContext.pop
      assert_equal 3, calls
    end

    ActiveSupport::ExecutionContext.with(after_change_callbacks: [].freeze, nestable: true) do
      ActiveSupport::ExecutionContext.after_change { calls += 1 }

      ActiveSupport::ExecutionContext.push
      assert_equal 4, calls

      ActiveSupport::ExecutionContext.flush
      assert_equal 5, calls

      ActiveSupport::ExecutionContext.pop
      assert_equal 6, calls
    end
  end
end
